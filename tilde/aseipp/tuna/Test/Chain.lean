-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Verilog
-- Lets `#guard` run the emitter while this module elaborates.
meta import Tuna.Backend.Verilog

/-!
# A chain of conflicting rules

`k` rules over one register `r`, rule `i` being `if r.rd0 == i then
r.wr0(r.rd0 + 1)`: each reads and writes `r` through port 0, so it fires
only if no earlier rule wrote `r`, and each wire of the log after it reads
the same wire before it three times. As trees, the log's circuits would
triple with every rule (the last rule's `fire` would have 1.2 × 10⁷ gates
at 14 rules); the compiler names the log after each rule instead (one
stage per rule, `Tuna.Circuit.Compile`), so that the circuits, the emitter and
the evaluation of the circuits (`Compiled.step`) take time linear in the
length of the chain. The `#guard`s print chains, check what they read as,
and run them by their circuits, at a length where a walk of the trees
would take days.

`main` times `Design.compile`, `Design.toVerilog` and one `Compiled.step`
for each `k` on its command line (`buck2 run :chain--bin -- 10 100 1000`).
-/

@[expose] public section

namespace Tuna.Chain

/-- The register every rule reads and writes. -/
def r : Reg := .mk' (.bits 16) 0

/-- `r`. -/
def scope : Scope := [("r", r.iface)]

/-- `rule i = if r.rd0 == v then r.wr0(r.rd0 + 1)`, named after `i`. -/
def rule (v i : Nat) : Rule scope where
  name := s!"r{i}"
  clock := "clk"
  body :=
    .ifThen (.binop .eq (.rd .p0 0) (.const (BitVec.ofNat 16 v)))
      (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1)))

/-- Rules `0` to `k - 1`, scheduled in that order, rule `i` testing `r`
against `i`, or against `i % period` if `period` is not `0`. -/
def body (k period : Nat) : Body scope :=
  .noMethods ((List.range k).map fun i => rule (if period = 0 then i else i % period) i)
    (Body.singleClock "clk" ((List.finRange _).map .rule))

/-- The chain of `k` rules over `r`. With a `period`, rules `period` apart
are alike, and so are the wires of the logs after them but for how many
rules they go back. -/
def design (k : Nat) (period : Nat := 0) : Design where
  name := s!"chain{k}"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top := .node' (body k period) (.cons "r" (.reg r) .nil)

/-- The compiled circuits of `D`'s first clock, reduced to a number so that
computing them cannot be skipped: a hash of the top of each rule's `fire`
wire. -/
def compileHash (D : Design) : Option UInt64 :=
  D.compile.map fun C =>
    ((C.clock (D.clocks.headD "clk")).fired.map fun (_, c) => Circuit.shape 3 c).foldl
      mixHash 7

/-- The state after one tick of `D`'s first clock from its initial state,
by evaluating its compiled circuits (`Compiled.step`), printed so that the
evaluation cannot be skipped. -/
def stepState (D : Design) : Option String :=
  D.compile.map fun C =>
    toString (D.formatState .empty
      (C.step .empty (D.clocks.headD "clk") (.silent _) (fun _ => false) (D.init .empty)))

/-- The state after `n` ticks of `D`'s first clock from its initial state,
each by evaluating its compiled circuits, printed. The circuits are
compiled once, and evaluated as `Compiled.step` does. -/
def stepRun (D : Design) (n : Nat) : Option String :=
  D.compile.map fun C =>
    let c := D.clocks.headD "clk"
    let cc := C.clock c
    toString (D.formatState .empty (cast (C.state_eq .empty).symm ((List.range n).foldl
      (fun R _ => C.flat.step .empty c cc (.silent _) (fun _ => false) R)
      (cast (C.state_eq .empty) (D.init .empty)))))

/-- `f ()`, and how long it took in nanoseconds. -/
@[noinline] def time {α : Type} (f : Unit → α) : IO (α × Nat) := do
  let t0 ← IO.monoNanosNow
  let a ← IO.lazyPure f
  let t1 ← IO.monoNanosNow
  return (a, t1 - t0)

/-- Nanoseconds as milliseconds with two decimals. -/
def ms (ns : Nat) : String :=
  let c := (ns + 5000) / 10000
  s!"{c / 100}.{if c % 100 < 10 then "0" else ""}{c % 100}"

/-- The lines of the chain of `k` rules, printed. -/
def verilogLines (k : Nat) : List String := ((design k).toVerilog.toOption.getD "").splitOn "\n"

end Tuna.Chain

open Tuna.Chain

/-! ## The chain, printed -/

-- Rule `i` fires if no earlier rule wrote `r` (`r1_fired`, `r2_fired`,
-- `r3_fired`; `r0` always fires), and whether it writes `r` is a wire
-- (`n0`, `n1`, `n3`, `n5`): it fires and `r` is `i`. `r_next` is `r + 1` if
-- one of them writes.
#guard (design 4).toVerilog.toOption == some r#"// The design chain4, compiled by Tuna. One tick of a clock is one rising edge.
module chain4 (
  input logic clk
);

  // State
  logic [15:0] r = 16'h0000;

  // Logic
  wire n0 = r == 16'h0000;
  wire r1_fired = ~n0;
  wire n1 = r1_fired & (r == 16'h0001);
  wire n2 = n0 | n1;
  wire r2_fired = ~n2;
  wire n3 = r2_fired & (r == 16'h0002);
  wire n4 = n2 | n3;
  wire r3_fired = ~n4;
  wire n5 = r3_fired & (r == 16'h0003);
  wire [15:0] r_next = (n4 | n5) ? ((n5 | (n3 | (n1 | n0))) ? (r + 16'h0001) : 16'h0000) : r;
  wire r0_fired = 1'b1;

  // Updates
  always_ff @(posedge clk) r <= r_next;
endmodule
"#

-- At 28 rules, where the trees have some 10¹³ gates: three lines per rule
-- (whether it fires, whether it writes, whether one so far wrote), and each
-- rule's test of `r` printed once.
#guard (verilogLines 28).length == 97
#guard (List.range 28).all fun i =>
  ((verilogLines 28).filter (·.contains s!"r == {Tuna.Verilog.literal 16 i}")).length == 1

-- Run by its circuits, stage by stage: from 0, rule `i` fires at tick `i`,
-- until `r` is 28, which no rule tests.
#guard stepState (design 28) == some "{ r := 0x0001#16 }"
#guard stepRun (design 28) 27 == some "{ r := 0x001b#16 }"
#guard stepRun (design 28) 30 == some "{ r := 0x001c#16 }"

open Tuna in
/-- For each `k` given, the time to compile the chain of `k` rules, to
print it as SystemVerilog and to run one tick by its circuits (each of
which compiles it again), the number of lines printed and the state after
the tick; after `--print`, the SystemVerilog too, and after `--period n`,
of chains whose rules repeat every `n`. -/
def main (args : List String) : IO UInt32 := do
  let mut print := false
  let mut period := 0
  let mut periodNext := false
  for arg in args do
    if periodNext then
      period := arg.toNat?.getD 0
      periodNext := false
      continue
    if arg == "--print" then print := true; continue
    if arg == "--period" then periodNext := true; continue
    let some k := arg.toNat? | IO.eprintln s!"not a number: {arg}"; return 2
    let (h, tc) ← time fun _ => compileHash (design k period)
    let (v, tv) ← time fun _ => (design k period).toVerilog.toOption
    let lines := ((v.getD "").splitOn "\n").length
    let (st, ts) ← time fun _ => stepState (design k period)
    IO.println (s!"k = {k}: compile {ms tc} ms, toVerilog {ms tv} ms, step {ms ts} ms, " ++
      s!"{lines} lines ({h.getD 0}), {st.getD "no state"}")
    if print then IO.print (v.getD "")
  return 0

end
