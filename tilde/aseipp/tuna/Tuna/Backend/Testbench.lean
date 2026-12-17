-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Cpp
public import Tuna.Backend.Verilog

/-!
# A testbench for the SystemVerilog

`tuna testbench <design>` (`Testbench.program`) prints a C++ harness for
Verilator's model of the module that `tuna verilog --flatten --externs
<design>` prints, which runs it as the C++ simulator runs its model and
prints the plain trace the RTL can show, `tuna run --plain --rtl`
(`Cpp.runEvents` with `rtl`), so that the two are compared byte for byte
as the C++ simulator is compared with `tuna run --plain`.

- **The program** is the C++ simulator's (`Cpp.prelude`, included as it
  is: the stimulus reader `parse_stimulus`, `fit`, `run_events`,
  `bracket`, `read_args`, the values `bits` and `wide`, `hex`, `entries`
  with its FNV-1a digest) and the design's `describe()`
  (`Cpp.describeCode`), so it takes the same command line, `[cycles]
  [--stimulus file]`, reads a stimulus with the same reader and the same
  errors, and prints values, memories and digests with the same code.
  What is its own is Verilator's side: the model, `Vtuna` (`verilator
  --prefix Vtuna`), driven through its ports and read through its
  signals, every one of them public (`--public-flat-rw`), by the names the
  emitter chose (`Verilog.Emitted`), as Verilator writes them in C++
  (`verilatorName`); and Verilator's values converted to the prelude's: a
  signal of up to 64 bits is an integer, a wider one a `VlWide` of 32-bit
  words, which `vl_u128` and `vl_wide` read into a `u128` or a `wide`.
- **A tick** of the clock `c` sets the inputs of the tick (each action
  method's enable and argument, each value method's argument) and its
  synchronous resets, every other reset low, and evaluates the model: the
  circuits of the cycle are combinational in the state it started in and
  those inputs, and the harness reads them there, which rules fired (each
  rule's `<rule>_fired`) and what the outputs of `c`'s schedule returned
  (`<m>_ret`, `<m>_ok`). Then the edge: the asynchronous resets the tick
  asserts rise with the clock, in one evaluation, so that a register or a
  module with `posedge clk or posedge arst` takes its reset at the edge, as
  the commit does, and not before the cycle's circuits are read; then the
  clock falls. One tick is one rising edge, as the emitter says.
- **An asynchronous reset** `async rs` raises the reset's port, evaluates,
  lowers it and evaluates: every register and module sensitive to its
  rising edge takes its reset at once, with no clock edge
  (`Design.asyncReset`).
- **The state** after each event is a line per register (one of 0 bits
  has no signal and prints `0x0#0`) and per memory (its entries copied
  into a `std::array` of the C++ simulator's type, printed by `entries`),
  in scope order, named by their paths. An extern instance has no line:
  its module keeps its state in a form of its own (a library module in
  arrays and lengths, a user's as its user wrote it), which the harness
  cannot print as the oracle's `format` does; it shows in the registers
  and outputs that read it. The tick's line shows the rules that failed
  without why, and an output or input that failed as `get failed`: the
  circuits say whether, not why. `tuna run --plain --rtl` leaves out the
  same (`Cpp.stateLines`, `Cpp.tickLine`).
-/

@[expose] public section

namespace Tuna.Testbench

open Verilog (Emitted LeafName ClockNames)

/-- The prefix of Verilator's model (`verilator --prefix`): its class,
`Vtuna`, and its root, `Vtuna___024root`, which holds every signal. -/
def modelPrefix : String := "Vtuna"

/-- A SystemVerilog identifier as Verilator names it in C++: each `__`,
which C++ reserves, encoded as `___05F` (`_` and the hexadecimal code of
`_`), the rest as it is. The emitter's identifiers have no other
character that Verilator encodes (`Verilog.sanitize`). -/
def verilatorName (s : String) : String :=
  let rec go : List Char → List Char
    | '_' :: '_' :: rest => "___05F".toList ++ go rest
    | c :: rest => c :: go rest
    | [] => []
  String.ofList (go s.toList)

/-- A port of the module, as the harness drives or reads it. -/
def port (name : String) : String := s!"top.{verilatorName name}"

/-- A signal inside the module `E.module`, as the harness reads it. -/
def signal (E : Emitted) (name : String) : String :=
  s!"r.{verilatorName E.module}__DOT__{verilatorName name}"

/-- A signal of `w` bits read into the prelude's type of `w` bits
(`Cpp.cty`): a `uint64_t`, a `u128` or a `wide<w>`. -/
def read (w : Nat) (e : String) : String :=
  if w ≤ 64 then s!"uint64_t({e})" else if w ≤ 128 then s!"vl_u128({e})" else s!"vl_wide<{w}>({e})"

/-- The statement that sets a port of `w` bits to a stimulus's value `v`
(`bits`). -/
def write (w : Nat) (lhs v : String) : String :=
  if w ≤ 64 then s!"{lhs} = word({v}, 0);" else s!"vl_set({lhs}, {v});"

/-- The harness's helpers, after the prelude: Verilator's values as the
prelude's, and a stimulus's in Verilator's. -/
def helpers : List String :=
  ["",
   "// Verilator's values as the prelude's: a signal of up to 64 bits is an integer",
   "// (CData, SData, IData, QData), a wider one a VlWide<N> of N 32-bit words, the",
   "// least significant first, the bits above the width 0.",
   "template <std::size_t N> inline u128 vl_u128(const VlWide<N>& v) {",
   "  u128 r = 0;",
   "  for (std::size_t i = 0; i < N && i < 4; i++) r |= u128(v[i]) << (32 * i);",
   "  return r;",
   "}",
   "",
   "template <unsigned W, std::size_t N> inline wide<W> vl_wide(const VlWide<N>& v) {",
   "  wide<W> r;",
   "  for (std::size_t i = 0; i < N && i / 2 < wide<W>::words; i++)",
   "    r.w[i / 2] |= uint64_t(v[i]) << (32 * (i % 2));",
   "  r.trim();",
   "  return r;",
   "}",
   "",
   "// A stimulus's value in a VlWide.",
   "template <std::size_t N> inline void vl_set(VlWide<N>& x, const bits& v) {",
   "  for (std::size_t i = 0; i < N; i++) x[i] = EData(word(v, i / 2) >> (32 * (i % 2)));",
   "}"]

/-- The harness of the emitted module `E` of `D` (see the module's
documentation), after the prelude and `describe()`. -/
def harness (D : Design) (E : Emitted) : List String :=
  let I := D.iface
  let clocks := D.clocks.eraseDups
  let resets := Cpp.resetNames D
  let clockPort (c : String) : String := port ((E.clocks.lookup c).getD (Verilog.sanitize c))
  let resetPort (rs : String) : String := port ((E.resets.lookup rs).getD (Verilog.sanitize rs))
  let resetClock (rs : String) : String := ((Stimulus.resetDecl? D rs).map (·.clock)).getD ""
  let indexed (xs : List String) : List (Nat × String) := (List.range xs.length).zip xs
  -- The inputs of a tick: the value methods' arguments, the action
  -- methods' enables and arguments, and the synchronous resets, every
  -- asynchronous one low until the edge.
  let drive :=
    ["  // Sets the inputs of a tick and its synchronous resets; the asynchronous",
     "  // ones are low until the edge.",
     "  void drive(const stim_event& e) {"] ++
    ((List.finRange I.values.length).filterMap fun m =>
      (E.values[m.val]?.bind (·.1)).map fun a =>
        "    " ++ write I.values[m].arg.width (port a) s!"e.out_args[{m.val}]") ++
    ((List.finRange I.actions.length).flatMap fun m =>
      match E.actions[m.val]? with
      | some (en, arg, _) =>
        [s!"    {port en} = e.driven[{m.val}];"] ++
          (arg.map fun a =>
            ["    " ++ write I.actions[m].arg.width (port a) s!"e.in_args[{m.val}]"]).getD []
      | none => []) ++
    (indexed resets |>.map fun (k, rs) =>
      if D.isAsync rs then s!"    {resetPort rs} = 0;"
      else s!"    {resetPort rs} = e.asserted[{k}];") ++
    ["  }"]
  -- A tick of each clock: the line, then the edge.
  let tickOf (ci : Nat) (c : String) : List String :=
    let sched : ClockNames := (E.schedules.find? (·.clock == c)).getD ⟨c, [], [], []⟩
    let fired := sched.fired.map fun (rule, w) =>
      s!"      if ({signal E w}) std::printf(\" %s\", {Cpp.cstr rule}); " ++
        s!"else failed += {Cpp.cstr (" " ++ rule)};"
    let values := (List.finRange I.values.length).filter (sched.values.contains ·.val) |>.flatMap
      fun m =>
        let sig := I.values[m]
        match E.values[m.val]? with
        | some (_, ret, ok) =>
          let shown := match ret with
            | some r => s!"hex({read sig.ret.width (port r)}, {sig.ret.width}).c_str()"
            | none => "\"tt\""
          [s!"      if ({port ok}) std::printf(\"; %s = %s\", {Cpp.cstr sig.name}, {shown});",
           s!"      else std::printf(\"; %s failed\", {Cpp.cstr sig.name});"]
        | none => []
    let actions := (List.finRange I.actions.length).filter (sched.actions.contains ·.val) |>.flatMap
      fun m =>
        let sig := I.actions[m]
        match E.actions[m.val]? with
        | some (_, _, ok) =>
          [s!"      if (e.driven[{m.val}]) " ++
            s!"std::printf({port ok} ? \"; %s ok\" : \"; %s failed\", {Cpp.cstr sig.name});"]
        | none => []
    let asyncs := indexed resets |>.filterMap fun (k, rs) =>
      if D.isAsync rs && resetClock rs == c then some s!"      {resetPort rs} = e.asserted[{k}];"
      else none
    [s!"    {if ci = 0 then "if" else "} else if"} (e.index == {ci}) \{"] ++
      (if sched.fired.isEmpty then [] else ["      std::string failed;"] ++ fired ++
        ["      if (!failed.empty()) std::printf(\"; failed%s\", failed.c_str());"]) ++
      values ++ actions ++
      ["      std::printf(\"\\n\");",
       "      // The edge, with the asynchronous resets the tick asserts."] ++ asyncs ++
      [s!"      {clockPort c} = 1;", "      top.eval();", s!"      {clockPort c} = 0;",
       "      top.eval();"]
  let tick :=
    ["", "  // A tick of a clock (`stim_event`): its inputs and synchronous resets, the",
     "  // cycle's circuits read before the edge, the line of the trace, then the",
     "  // rising edge of the clock, with the asynchronous resets the tick asserts.",
     "  void tick(const stim_event& e, unsigned long k, const char* clk, " ++
       "const std::string& args) {",
     "    drive(e);", "    top.eval();",
     "    std::printf(\"tick %lu %s%s: fired\", k, clk, args.c_str());"] ++
    (indexed clocks |>.flatMap fun (ci, c) => tickOf ci c) ++
    (if clocks.isEmpty then [] else ["    }"]) ++ ["  }"]
  let asyncReset :=
    ["", "  // An asynchronous reset between ticks: its port rises and falls, with no",
     "  // clock edge.", "  void async_reset(std::size_t i) {"] ++
    (indexed resets |>.filterMap fun (k, rs) =>
      if D.isAsync rs then
        some (s!"    if (i == {k}) \{ {resetPort rs} = 1; top.eval(); " ++
          s!"{resetPort rs} = 0; top.eval(); }")
      else none) ++ ["  }"]
  let printState :=
    ["", "  // The state as the trace prints it: a line per register and memory, by path.",
     "  void print_state() {"] ++
    (E.leaves.flatMap fun (path, leaf) => match leaf with
      | .reg name w =>
        let v := if w = 0 then "uint64_t(0)" else read w (signal E name)
        [s!"    std::printf(\"  %s = %s\\n\", {Cpp.cstr path}, hex({v}, {w}).c_str());"]
      | .mem name addr data =>
        let entry := if data ≤ 64 then s!"{Cpp.sty data}({signal E name}[i])"
          else read data s!"{signal E name}[i]"
        ["    {", s!"      static std::array<{Cpp.sty data}, {2 ^ addr}> m;"] ++
          (if data = 0 then []
           else [s!"      for (std::size_t i = 0; i < m.size(); i++) m[i] = {entry};"]) ++
          [s!"      std::printf(\"  %s = %s\\n\", {Cpp.cstr path}, entries(m, {data}).c_str());",
           "    }"]
      | _ => []) ++ ["  }"]
  ["", "// Verilator's model of the design, driven and read as the trace says.",
   "struct testbench {", "  VerilatedContext ctx;", s!"  {modelPrefix} top\{&ctx};",
   s!"  {modelPrefix}___024root& r = *top.rootp;", ""] ++
    drive ++ tick ++ asyncReset ++ printState ++ ["};"] ++
  ["", "// The program: the run its arguments say, `[cycles] [--stimulus file]`",
   "// (`read_args`), printed as the plain trace of `tuna run --plain --rtl`.",
   "inline int run(int argc, char** argv) {",
   "  const design_desc d = describe();", "  run_events events;",
   "  if (int status = read_args(argc, argv, d, events)) return status;",
   "  std::unique_ptr<testbench> t(new testbench());", "  t->top.eval();",
   "  std::printf(\"initial\\n\");", "  t->print_state();",
   "  std::vector<unsigned long> ticks(d.clocks.size(), 0);",
   "  for (const stim_event& e : events) {",
   "    if (e.async) {", "      t->async_reset(e.index);",
   "      std::printf(\"async %s\\n\", d.resets[e.index].name);",
   "    } else {",
   "      t->tick(e, ++ticks[e.index], d.clocks[e.index], bracket(d, e));", "    }",
   "    t->print_state();", "  }", "  t->top.final();", "  return 0;", "}"]

/-- The testbench of `D` (see the module's documentation): a C++ program
for Verilator's model of `D.toVerilog lib true cert`, or why the design
does not compile (`Design.emitVerilog`). -/
def program (D : Design) (lib : List Externs.Extern := Externs.all)
    (cert : Certificate := .static) : Except String String := do
  let E ← D.emitVerilog lib false cert
  return joinLines
      [s!"// The testbench of the design {D.name}, generated by Tuna: a harness for",
       "// Verilator's model of `tuna verilog --flatten --externs` of it (`verilator --cc",
       s!"// --prefix {modelPrefix} --public-flat-rw`), which runs it as a stimulus says and",
       "// prints the plain trace of `tuna run --plain --rtl`. `<program> [cycles]",
       "// [--stimulus file]`, as the C++ simulator.", "",
       s!"#include \"{modelPrefix}.h\"", s!"#include \"{modelPrefix}___024root.h\"",
       "#include \"verilated.h\"", ""] ++
    Cpp.prelude ++
    joinLines (helpers ++ Cpp.describeCode D ++ harness D E) ++ "\n}  // namespace tuna\n\n" ++
    joinLines ["int main(int argc, char** argv) { return tuna::run(argc, argv); }"]

end Tuna.Testbench

/-- The design's testbench for Verilator (`Tuna.Testbench.program`), or why
its SystemVerilog cannot be printed, for the SystemVerilog compiled under
the certificate `cert` (`Design.toVerilog`). -/
def Tuna.Design.toTestbench (D : Tuna.Design) (cert : Tuna.Certificate := .static) :
    Except String String :=
  Tuna.Testbench.program D Tuna.Externs.all cert
