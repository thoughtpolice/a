-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
public import Tuna.Proofs.NetlistExpr
public import Test.Common
-- Lets `#guard` parse, elaborate, run and compile designs while this module
-- elaborates.
meta import Tuna.Driver
meta import Tuna.Proofs.NetlistExpr
meta import Test.Common

/-!
# A cascade of derived resets

`examples/cascade.tuna`, whose text is `cascadeText` (the test's program
checks that the file is it, and the stimulus): a power-on reset `por`
resets a stage whose output derives `sys`, an active-low asynchronous
reset, which resets a stage whose output derives `core`, asynchronous,
which resets a stage, a counter and an extern, and whose output derives
`srst`, synchronous. Asserting `por` puts every stage in reset at once, as
the RTL's wires do: a settle makes one pass more than the design has
asynchronous derived resets (`Design.settleAll`, `Design.settlePasses`),
each pass evaluating every condition on the state it starts from and then
applying them. Here: the design is well formed without a lint, the trace
the same as written, flattened, optimized, unoptimized and through the
circuits, the state right after the asynchronous reset with every stage
reset and every level asserted, and what fewer passes would leave; the
`sim-cascade-*`, `rtl-cascade-*` and `synth-cascade` targets compare the
C++ simulator and the SystemVerilog with the trace, and synthesize it.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Driver Tuna.Test

/-- `examples/cascade.tuna`. -/
def cascadeText : String := r#"// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// A cascade of derived resets (notes/design.md, "Semantics 2", settle): a
// power-on reset, `por`, asserted while the active-low pin `ext_n` is or for
// the first two cycles, as an IP's lock output would hold it, resets the
// first stage `a`; while `a` has not risen it asserts `sys`, an active-low
// asynchronous reset, which resets the second stage `b`; while `b` has not
// risen it asserts `core`, asynchronous, which resets the third stage `c`, a
// counter and an extern; and while `c` has not risen it asserts `srst`, the
// design's synchronous reset, of a last counter and of `w`, which reads its
// level. Each stage rises a cycle after its reset is released. Asserting
// `por` puts every stage in reset at once, as the RTL's wires do: a settle
// makes a pass per asynchronous derived reset, and one more for the levels.
// The outputs read each reset's level through a stage's port bound to it.

design cascade
module stage() @(clk, rst : async @clk) : {
    value up : unit -> bool @clk;
    value held : unit -> bool @clk }
  reg q : bool @clk = 0 reset rst
  reset lvl = rst
  rule rise @clk =
    q.wr0(1)
  method up(arg) =
    q.rd0
  method held(arg) =
    lvl.asserted
  schedule clk = [rise]
module stageLow() @(clk, rst_n : async low @clk) : {
    value up : unit -> bool @clk;
    value held : unit -> bool @clk }
  reg q : bool @clk = 0 reset rst_n
  reset lvl = rst_n
  rule rise @clk =
    q.wr0(1)
  method up(arg) =
    q.rd0
  method held(arg) =
    lvl.asserted
  schedule clk = [rise]
module watch() @(clk, rst : sync @clk) : { value held : unit -> bool @clk }
  reset lvl = rst
  method held(arg) =
    lvl.asserted
module top @(clk, ext_n : async low @clk) : {
    value por_on : unit -> bool @clk;
    value sys_on : unit -> bool @clk;
    value core_on : unit -> bool @clk;
    value srst_on : unit -> bool @clk;
    value count : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value late : unit -> bits 8 @clk }
  extern ip = tick : { value count : unit -> bits 32 @clk } @(clk)
  reset ext = ext_n
  reset por : async @clk = ext.asserted || ip.count <u 2
  inst a = stage() @(clk, por)
  reset sys : async low @clk = a.up
  inst b = stageLow() @(clk, sys)
  reset core : async @clk = not(b.up)
  inst c = stage() @(clk, core)
  reg n : bits 8 @clk = 0 reset core
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, core)
  reset srst : sync @clk = not(c.up)
  inst w = watch() @(clk, srst)
  reg m : bits 8 @clk = 0 reset srst
  rule step @clk =
    n.wr0(n.rd0 + 1);
    m.wr0(m.rd0 + 1)
  method por_on(arg) =
    a.held
  method sys_on(arg) =
    b.held
  method core_on(arg) =
    c.held
  method srst_on(arg) =
    w.held
  method count(arg) =
    n.rd0
  method ticks(arg) =
    t.count
  method late(arg) =
    m.rd0
  schedule clk = [value por_on; value sys_on; value core_on; value srst_on; value count;
    value ticks; value late; step; inst a; inst b; inst c]
"#

/-- `stimuli/cascade.stim`. -/
def cascadeStim : String := r#"# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# `cascade` (examples/cascade.tuna): `por` holds for the first two ticks,
# then each stage rises a tick after the one before it, releasing the next
# reset: `a` at the third tick's edge, `b` at the fourth, `c` at the fifth,
# when the counter and the extern on `core` start, and the counter on `srst`
# a tick later; `async ext_n` asserts `por` and puts every stage, the counter
# and the extern on `core` back at once; the next tick releases `ext_n`, and
# the stages rise again one after the other; a tick asserting `ext_n` asserts
# `por` after its edge, the whole cascade with it.
tick clk
tick clk
tick clk                   # a rises: sys released
tick clk                   # b rises: core released
tick clk                   # c rises: srst released; n and t count from here
tick clk
tick clk
async ext_n                # por at once, and sys, core, srst after it
tick clk                   # por released, sys, core and srst still asserted
tick clk
tick clk
tick clk
tick clk
tick clk ext_n             # por after the edge, the cascade with it
tick clk
tick clk
"#

/-- The example, elaborated. -/
def cascade? : Option Design := (Design.parse cascadeText).toOption

/-- The design files the driver is given. -/
def files : Files := [("cascade.tuna", .ok cascadeText), ("cascade.stim", .ok cascadeStim)]

/-! ## The design

Well formed, without a lint: a cascade is no problem, only a loop would be
(`Problem.derivedResetLoop`). Three asynchronous derived resets, four
passes a settle, the flattening's as many. -/

#guard cascade?.isSome
#guard cascade?.map (·.problems) == some []
#guard cascade?.map (·.lints) == some []
#guard (exec ["check", "cascade.tuna"] files).out == "cascade: well formed, 0 lints\n"
#guard cascade?.map (·.derived) ==
  some [([], "por", "clk", .async), ([], "sys", "clk", .async), ([], "core", "clk", .async),
    ([], "srst", "clk", .sync)]
#guard cascade?.map (·.settlePasses) == some 4
#guard cascade?.map (·.flatten.settlePasses) == some 4

/-! ## The trace

The stimulus's trace is the same from the design as written, flattened,
optimized and without the optimizations, and through the compiled
circuits. -/

/-- The plain trace of the stimulus, with the given options. -/
def traceOf (opts : List String) : String :=
  (exec (["run", "--plain"] ++ opts ++ ["cascade.tuna", "--stimulus", "cascade.stim"]) files).out

/-- The trace's lines. -/
def traceLines : List String := (traceOf []).splitOn "\n"

#guard traceOf [] == traceOf ["--no-opt"]
#guard traceOf [] == traceOf ["--no-opt", "--flatten"]
#guard traceOf [] == traceOf ["--flatten"]
-- Through the circuits, whose trace leaves the externs' states out.
#guard (traceLines.filter fun l =>
    !(l.startsWith "  ip =" || l.startsWith "  t =")) ==
  (traceOf ["--rtl"]).splitOn "\n"
-- The stages rise one a tick: `a` at the third tick's edge, `b` at the
-- fourth, `c` at the fifth, when the counter and the extern on `core` start.
#guard traceLines.contains
  ("tick 4 clk: fired step a.rise b.rise c.rise; por_on = 0x0#1; sys_on = 0x0#1; " ++
    "core_on = 0x1#1; srst_on = 0x1#1; count = 0x00#8; ticks = 0x00000000#32; late = 0x00#8")
#guard traceLines.contains
  ("tick 6 clk: fired step a.rise b.rise c.rise; por_on = 0x0#1; sys_on = 0x0#1; " ++
    "core_on = 0x0#1; srst_on = 0x0#1; count = 0x01#8; ticks = 0x00000001#32; late = 0x00#8")
-- `async ext_n` asserts `por`, and every stage, the counter and the extern on
-- `core` are back at once, before the next tick; `m`, on the synchronous
-- `srst`, waits for the next edge.
#guard (traceLines.dropWhile (· != "async ext_n")).take 8 ==
  ["async ext_n", "  ip = 0x00000007#32", "  a.q = 0x0#1", "  b.q = 0x0#1", "  c.q = 0x0#1",
   "  n = 0x00#8", "  t = 0x00000000#32", "  m = 0x02#8"]

/-! ## Every stage at once

The state right after the asynchronous reset: every stage reset and every
level of a reset of the cascade asserted, `srst`'s too. A pass applies the
asynchronous derived resets asserted on the state it starts from, so each
pass reaches one stage further; the last sets every level from the
settled state. With as many passes as asynchronous derived resets, three,
the stages are reset but `srst`'s level, read through `w`, is that of the
state before the last stage was; with one, the semantics before
`Design.settleAll`, only the first stage is. -/

/-- The registers and levels (`regs`) after seven ticks and `async ext_n`
settled in `passes` passes, each forced as `Design.settleAllForced` forces
it, or as `Design.asyncReset` settles it. -/
def afterAsync (passes : Option Nat := none) : List (String × Nat) :=
  match cascade? with
  | some D =>
    let O := Externs.oracle
    let s := (D.runCycles .fjfj O (List.replicate 7 (.silent "clk")) (D.start O)).1
    let s' := match passes with
      | none => D.asyncReset O "ext_n" s
      | some k => Nat.iterate (fun s => D.top.force O Module.tickMems (D.settle O s)) k
        (D.reset O (· == "ext_n") (D.level O "ext_n" true s))
    regs O D s'
  | none => []

-- Before it: every stage up, no level asserted.
#guard (match cascade? with
  | some D =>
    let O := Externs.oracle
    regs O D (D.runCycles .fjfj O (List.replicate 7 (.silent "clk")) (D.start O)).1
  | none => []) ==
  [("ext", 0), ("a.q", 1), ("a.lvl", 0), ("b.q", 1), ("b.lvl", 0), ("c.q", 1), ("c.lvl", 0),
   ("n", 3), ("w.lvl", 0), ("m", 2)]
-- After it: every stage reset, every level asserted.
#guard afterAsync ==
  [("ext", 1), ("a.q", 0), ("a.lvl", 1), ("b.q", 0), ("b.lvl", 1), ("c.q", 0), ("c.lvl", 1),
   ("n", 0), ("w.lvl", 1), ("m", 2)]
#guard afterAsync == afterAsync (some 4)
-- A pass more changes nothing.
#guard afterAsync == afterAsync (some 5)
-- Three passes: the stages reset, `srst`'s level not yet.
#guard afterAsync (some 3) ==
  [("ext", 1), ("a.q", 0), ("a.lvl", 1), ("b.q", 0), ("b.lvl", 1), ("c.q", 0), ("c.lvl", 1),
   ("n", 0), ("w.lvl", 0), ("m", 2)]
-- One pass: the first stage only.
#guard afterAsync (some 1) ==
  [("ext", 1), ("a.q", 0), ("a.lvl", 1), ("b.q", 1), ("b.lvl", 0), ("c.q", 1), ("c.lvl", 0),
   ("n", 3), ("w.lvl", 0), ("m", 2)]

/-! ## The SystemVerilog

Each derived reset is a wire, and each stage's register is reset by the
wire of the reset before it, in its polarity: the RTL settles the cascade
by itself. -/

/-- `tuna verilog examples/cascade.tuna`, line by line. -/
def verilogLines : List String := ((exec ["verilog", "cascade.tuna"] files).out.splitOn "\n")

#guard ["  wire sys = a_q;", "  wire por = ~ext_n | (ip_count_ret < 32'h00000002);",
    "  wire core = ~b_q;", "  wire srst = ~c_q;", "    .arst(core),",
    "  always_ff @(posedge clk or posedge por)", "  always_ff @(posedge clk or negedge sys)",
    "  always_ff @(posedge clk or posedge core)", "    if (srst) m <= 8'h00;"].all
  verilogLines.contains

/-! ## The netlist's derived wires

The netlist the emitter prints (`Verilog.buildAll`) has a root per derived
reset, its signal (`Verilog.derivedSignal`), which `Design.netlist_derived`
proves to be the reset's assertion at its polarity's asserted level. Here
on every state of a run of the flattened design, asserting and releasing
the cascade, with the netlist evaluated with no input driven and no reset
asserted, which it does not read; the netlist steps as `build`'s, whose
nodes are its first (`Verilog.buildAll_extending`,
`Verilog.Built.step_of_extending`); and the printed module, reading the
derived resets from the wires and settling from them (`Verilog.Plan.step`,
`Verilog.Built.settleAll`), ticks as the semantics does, and an
asynchronous reset settled from the wires (`Verilog.Built.asyncReset`) is
the semantics' (`Design.printed_step_wf`,
`Verilog.Built.DerivedWires.asyncReset_eq`). -/

/-- The flattened example, compiled, with the states of seven ticks,
`async ext_n` and six ticks more. -/
def compiledRun : Option ((D : Design) × Compiled D × List (D.State Externs.oracle)) :=
  cascade?.bind fun T =>
    let D := T.flatten
    D.compile.map fun C =>
      let tick : Design.CycleEvent D := .silent "clk"
      let evs : List (Design.CycleEvent D) :=
        List.replicate 7 tick ++ [.asyncReset "ext_n"] ++ List.replicate 6 tick
      ⟨D, C, (D.runCycles .fjfj Externs.oracle evs (D.start Externs.oracle)).2.map (·.state)⟩

/-- On each state of `compiledRun`, each derived root of `buildAll`, by
name, with whether its reset is asserted and whether its node's value is
the assertion at the asserted level. -/
def derivedWires : List (List (String × Bool × Bool)) :=
  match compiledRun with
  | some ⟨D, C, states⟩ =>
    let O := Externs.oracle
    let B := Verilog.buildAll D C
    states.map fun s =>
      let R := cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) s)
      (C.flat.body.derived.zip B.derived).map fun (d, (name, i)) =>
        let a := d.asserted O (fun j => (C.flat.leaves j).toModule) R
        (name, a, B.val C O R (.silent _) (fun _ => false) i ==
          (BitVec.ofBool (a == d.polarity.assertedLevel)).toNat)
  | none => []

#guard compiledRun.isSome
#guard derivedWires.length == 14
-- Every derived root is its reset's, and every node its assertion.
#guard derivedWires.all fun ws => ws.map (·.1) == ["por", "sys", "core", "srst"] && ws.all (·.2.2)
-- After `async ext_n`, every reset of the cascade asserted at once.
#guard (derivedWires[7]?.map fun ws => ws.map (·.2.1)) == some [true, true, true, true]
-- After seven ticks, none; the last tick of the run, `por` released and
-- the stages not yet up.
#guard (derivedWires[6]?.map fun ws => ws.map (·.2.1)) == some [false, false, false, false]
#guard (derivedWires[13]?.map fun ws => ws.map (·.2.1)) == some [false, false, false, false]
-- The netlist printed steps as `build`'s does, at every tick of the run.
#guard match compiledRun with
  | some ⟨D, C, states⟩ =>
    let key (s : D.State Externs.oracle) : List (String × Nat) × String :=
      (regs Externs.oracle D s, toString (D.formatState Externs.oracle s))
    states.all fun s =>
      key ((Verilog.buildAll D C).step C Externs.oracle "clk" (.silent _) (fun _ => false) s) ==
        key ((Verilog.build D C).step C Externs.oracle "clk" (.silent _) (fun _ => false) s)
  | none => false
-- The printed module ticks as the semantics does, with no reset asserted
-- and with every one, at every state of the run, its derived resets read
-- from the wires and its settles made from them; and `async ext_n` from
-- each state, settled from the wires, is the semantics'.
#guard match compiledRun with
  | some ⟨D, C, states⟩ =>
    let O := Externs.oracle
    let B := Verilog.buildAll D C
    let key (s : D.State O) : List (String × Nat) × String :=
      (regs O D s, toString (D.formatState O s))
    states.all fun s =>
      [fun _ => false, fun _ => true].all (fun (resets : String → Bool) =>
        key ((Verilog.plan B).step B C O "clk" (.silent _) resets s) ==
          key (D.tick .fjfj O "clk" (.silent _) s resets).1) &&
        key (B.asyncReset C O "ext_n" s) == key (D.asyncReset O "ext_n" s)
  | none => false

/-! ## The C++ simulator

`settle()` makes the passes, four, each the single pass it was. -/

#guard ((exec ["cpp", "cascade.tuna"] files).out.splitOn "\n").contains
  "    for (int pass = 0; pass < 4; pass++) {"

/-! ## The files -/

/-- Checks that `examples/cascade.tuna` and `stimuli/cascade.stim`, under
the two directories given, are `cascadeText` and `cascadeStim`, which the
checks above are about. -/
def main (args : List String) : IO UInt32 := do
  let [examples, stimuli] := args
    | IO.eprintln "usage: cascade--bin <examples dir> <stimuli dir>"; return 2
  let mut failed := false
  for (path, want) in
      [(s!"{examples}/cascade.tuna", cascadeText), (s!"{stimuli}/cascade.stim", cascadeStim)] do
    if (← IO.FS.readFile path) != want then
      IO.eprintln s!"{path} is not the text Test/Cascade.lean checks; copy it there"
      failed := true
    else IO.println s!"{path}: the text Test/Cascade.lean checks"
  return if failed then 1 else 0
