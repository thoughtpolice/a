-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Verilog
public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the emitter while this module elaborates.
meta import Tuna.Verilog
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# The SystemVerilog emitter

Designs compiled and printed whole, compared with the text they should
read as: these goldens are where the emitter's output is judged. Kôika's
`collatzEhr` is one register and its two rules' data path; `io` shows
the ports of methods; `twoClocks` a synchronous and an asynchronous
reset; `pipeline` externs, and a register whose name is a reserved word;
and three designs of this file an extern with an action method, a module
with all its methods in its schedule, and an extern with a port for a
reset of its clock. Then checks of every design:
which compile, and that every wire declared is used; and the designs with
sub-modules, flattened.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

/-! ## Designs -/

-- Kôika §2.3: `n0` is what `multiply` reads through port 1, `divide`'s
-- write or `r`; the next value is `multiply`'s write or that.
#guard collatzEhr.design.toVerilog == some r#"// The design collatzEhr, compiled by Tuna. One tick of a clock is one rising edge.
module collatzEhr (
  input logic clk
);

  // State
  logic [7:0] r = 8'h07;

  // Logic
  wire [7:0] n0 = (r[0] == 1'b0) ? (r >> 8'h01) : r;
  wire [7:0] r_next = (n0[0] == 1'b1) ? ((8'h03 * n0) + 8'h01) : n0;

  // Updates
  always_ff @(posedge clk) r <= r_next;
endmodule
"#

-- `get` reads `put`'s write through port 1, and `bump` adds one to it.
-- Both methods always succeed.
#guard io.design.toVerilog == some r#"// The design io, compiled by Tuna. One tick of a clock is one rising edge.
module io (
  input logic clk,
  output logic [7:0] get_ret,
  output logic get_ok,
  input logic put_en,
  input logic [7:0] put_arg,
  output logic put_ok
);

  // State
  logic [7:0] v = 8'h00;

  // Logic
  assign get_ret = put_en ? put_arg : v;
  wire [7:0] v_next = get_ret + 8'h01;
  assign get_ok = 1'b1;
  assign put_ok = 1'b1;

  // Updates
  always_ff @(posedge clk) v <= v_next;
endmodule
"#

-- `rstA` is synchronous and `rstB` asynchronous.
#guard twoClocks.design.toVerilog == some r#"// The design twoClocks, compiled by Tuna. One tick of a clock is one rising edge.
module twoClocks (
  input logic clkA,
  input logic clkB,
  input logic rstA,
  input logic rstB
);

  // State
  logic [7:0] a = 8'h00;
  logic [7:0] s1 = 8'h00;
  logic [7:0] s2 = 8'h00;

  // Logic
  wire [7:0] a_next = a + 8'h01;

  // Updates
  always_ff @(posedge clkA)
    if (rstA) a <= 8'h00;
    else a <= a_next;
  always_ff @(posedge clkB or posedge rstB)
    if (rstB) begin
      s1 <= 8'h00;
      s2 <= 8'h00;
    end else begin
      s1 <= a;
      s2 <= s1;
    end
endmodule
"#

-- The netlist finds that `do_f1` always fires: its `empty.rd1` sees
-- `do_f2`'s write when `do_f2` fires, and a set `empty` otherwise. The
-- register `input` is `input_`, since `input` is a reserved word.
#guard pipeline.design.toVerilog == some r#"// The design pipeline, compiled by Tuna. One tick of a clock is one rising edge.
module pipeline (
  input logic clk
);

  // State
  logic [7:0] clock = 8'h00;
  logic [7:0] input_ = 8'h00;
  logic [7:0] r = 8'h00;
  logic empty = 1'b1;
  logic [7:0] out = 8'h00;

  // Extern results
  wire [7:0] input_stream_apply_ret;
  wire [7:0] f1_apply_ret;
  wire [7:0] f2_apply_ret;

  // Logic
  wire [7:0] clock_next = clock + 8'h01;
  wire [7:0] out_next = ~empty ? f2_apply_ret : out;

  // Externs
  input_stream input_stream (
    .clk(clk),
    .apply_arg(clock),
    .apply_ret(input_stream_apply_ret)
  );
  f1 f1 (
    .clk(clk),
    .apply_arg(input_stream_apply_ret),
    .apply_ret(f1_apply_ret)
  );
  f2 f2 (
    .clk(clk),
    .apply_arg(r),
    .apply_ret(f2_apply_ret)
  );

  // Updates
  always_ff @(posedge clk) begin
    clock <= clock_next;
    input_ <= input_stream_apply_ret;
    r <= f1_apply_ret;
    empty <= 1'b0;
    out <= out_next;
  end
endmodule
"#

namespace accum

/-- An accumulator: `peek` reads it, `add` adds to it. -/
def iface : Interface := ⟨[⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- Where `look` copies the accumulator. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[look; add_seen; add_one]`: `look` is `seen.wr0(acc.peek())`,
`add_seen` is `acc.add(seen.rd0)`, which never fires since `look` wrote
`seen`, and `add_one` is `acc.add(1)`. -/
def body : Body scope :=
  .noMethods
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_seen", "clk", .act 0 0 (.rd .p0 1)⟩,
     ⟨"add_one", "clk", .act 0 0 (.const 1)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2])

/-- The rules over the accumulator and a register. -/
def design : Design where
  name := "accum"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top := .node' body (.cons "acc" (.extern "accum" iface) (.cons "seen" (.reg seen) .nil))

end accum

namespace fifoTop

open fifo1 in
/-- `fifo1`'s body, its schedule `[canDeq; first; deq; canEnq; enq]`. -/
def body : Body scope where
  iface := iface
  rules := []
  values := (ValueBodies.cons first (.cons canEnq (.cons canDeq .nil)) :
    ValueBodies scope iface.values).get
  actions := (ActionBodies.cons deq (.cons enq .nil) : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk" [.valueAt 2, .valueAt 0, .actionAt 0, .valueAt 1, .actionAt 1]

/-- The FIFO as a design, with a synchronous reset. -/
def design : Design where
  name := "fifo"
  clocks := ["clk"]
  resets := [⟨"rst", "clk", .sync⟩]
  iface := fifo1.iface
  top := .node' body
    (.cons "valid" (.reg { fifo1.valid with reset := some "rst" })
      (.cons "data" (.reg fifo1.data) .nil))

end fifoTop

-- `add_one` fires when the extern accepts `add(1)`. The design's module
-- would have the extern's name, so it is `accum_top`.
#guard accum.design.toVerilog == some r#"// The design accum, compiled by Tuna. One tick of a clock is one rising edge.
module accum_top (
  input logic clk
);

  // State
  logic [7:0] seen = 8'h00;

  // Extern results
  wire acc_add_rdy;
  wire [7:0] acc_peek_ret;

  // Logic
  wire [7:0] acc_add_arg = acc_add_rdy ? 8'h01 : 8'h00;

  // Externs
  accum acc (
    .clk(clk),
    .add_rdy_arg(8'h01),
    .add_rdy(acc_add_rdy),
    .peek_ret(acc_peek_ret),
    .add_en(acc_add_rdy),
    .add_arg(acc_add_arg)
  );

  // Updates
  always_ff @(posedge clk) seen <= acc_peek_ret;
endmodule
"#

-- The FIFO's outputs, and its `valid` with a synchronous reset.
#guard fifoTop.design.toVerilog == some r#"// The design fifo, compiled by Tuna. One tick of a clock is one rising edge.
module fifo (
  input logic clk,
  input logic rst,
  output logic [7:0] first_ret,
  output logic first_ok,
  output logic canEnq_ret,
  output logic canEnq_ok,
  output logic canDeq_ret,
  output logic canDeq_ok,
  input logic deq_en,
  output logic deq_ok,
  input logic enq_en,
  input logic [7:0] enq_arg,
  output logic enq_ok
);

  // State
  logic valid = 1'b0;
  logic [7:0] data = 8'h00;

  // Logic
  wire n0 = ~(deq_en & valid) & valid;
  assign canEnq_ret = ~n0;
  wire n1 = enq_en & canEnq_ret;
  wire valid_next = n1 | n0;
  wire [7:0] data_next = n1 ? enq_arg : data;
  assign first_ret = valid ? data : 8'h00;
  assign first_ok = valid;
  assign canEnq_ok = 1'b1;
  assign canDeq_ret = valid;
  assign canDeq_ok = 1'b1;
  assign deq_ok = valid;
  assign enq_ok = canEnq_ret;

  // Updates
  always_ff @(posedge clk)
    if (rst) valid <= 1'b0;
    else valid <= valid_next;
  always_ff @(posedge clk) data <= data_next;
endmodule
"#

namespace resetAcc

/-- An accumulator on `clk`: `peek` reads it, `add` adds to it. -/
def iface : Interface := ⟨[⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- Where `look` copies the accumulator. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[look; add_one]` on `clk`. -/
def body : Body scope :=
  .noMethods
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_one", "clk", .act 0 0 (.const 1)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over the accumulator and a register, with the resets `rst`
on `clk` and `rst2` on `clk2`. -/
def design : Design where
  name := "resetAcc"
  clocks := ["clk", "clk2"]
  resets := [⟨"rst", "clk", .sync⟩, ⟨"rst2", "clk2", .async⟩]
  iface := .empty
  top := .node' body (.cons "acc" (.extern "accum" iface) (.cons "seen" (.reg seen) .nil))

end resetAcc

-- An extern instance gets a port for each reset on a clock of its methods,
-- as it gets one for each such clock: `rst`, and not `rst2`, a reset of
-- `clk2`, which a tick of `clk2` presents to every extern in the semantics
-- but which an extern outside that clock domain is expected to ignore, as
-- it ignores the ticks of `clk2`.
#guard resetAcc.design.toVerilog == some r#"// The design resetAcc, compiled by Tuna. One tick of a clock is one rising edge.
module resetAcc (
  input logic clk,
  input logic clk2,
  input logic rst,
  input logic rst2
);

  // State
  logic [7:0] seen = 8'h00;

  // Extern results
  wire acc_add_rdy;
  wire [7:0] acc_peek_ret;

  // Logic
  wire [7:0] acc_add_arg = acc_add_rdy ? 8'h01 : 8'h00;

  // Externs
  accum acc (
    .clk(clk),
    .rst(rst),
    .add_rdy_arg(8'h01),
    .add_rdy(acc_add_rdy),
    .peek_ret(acc_peek_ret),
    .add_en(acc_add_rdy),
    .add_arg(acc_add_arg)
  );

  // Updates
  always_ff @(posedge clk) seen <= acc_peek_ret;
endmodule
"#

/-! ## Every design -/

/-- Every design of the registry and of this file. -/
def designs : List Design :=
  (all.map (·.design)) ++ [accum.design, fifoTop.design, resetAcc.design]

-- Every design compiles but the two whose top module has a sub-module.
#guard designs.all fun D => D.toVerilog.isSome == !["fifoPipe", "fjfjViolation"].contains D.name

/-- The identifiers of a line of SystemVerilog. -/
def idents (line : String) : List String :=
  let (words, cur) := line.toList.foldl
    (fun (acc : List String × List Char) c =>
      if c.isAlphanum || c == '_' then (acc.1, acc.2 ++ [c])
      else if acc.2.isEmpty then acc else (acc.1 ++ [String.ofList acc.2], []))
    ([], [])
  let words := if cur.isEmpty then words else words ++ [String.ofList cur]
  words.filter fun w => !(w.toList.head?.map Char.isDigit).getD true

/-- The name a line declares, if it declares a wire: the last identifier
before its `=` or `;`. -/
def wireDecl? (line : String) : Option String :=
  if line.startsWith "  wire " then
    (idents ((line.splitOn " = ").head!.takeWhile (· != ';')).toString).getLast?
  else none

/-- The wires a module declares that no other line reads. -/
def unusedWires (v : String) : List String :=
  let lines := v.splitOn "\n"
  lines.filterMap fun line => (wireDecl? line).bind fun w =>
    if (lines.filter (· != line)).any fun l => (idents l).contains w then none else some w

-- Every wire is read: by another wire, an output, an instance, or an
-- update.
#guard designs.all fun D => (D.toVerilog.map unusedWires).getD [] == []
#guard unusedWires "  wire a = b;\n  wire c = a;\n" == ["c"]

/-! ## The program -/

#guard Driver.exec ["verilog", "memFwd"] == { out := memFwd.design.toVerilog.get! }
#guard (Driver.exec ["verilog", "fifoPipe"]).code == 2
#guard (Driver.exec ["verilog", "fifoPipe"]).err.startsWith "tuna: fifoPipe cannot be compiled"
#guard (Driver.exec ["verilog"]).err.startsWith "tuna: wrong arguments for verilog"

/-! ## Flattened designs

A design with sub-modules compiles once flattened (`--flatten`): the
FIFO's registers are the module's, `q.valid` and `q.data`, and its token
`q.tok` is not printed. `consume` runs first and empties a full FIFO
through port 0; `produce` then sees it empty through port 1 and fills it,
so the FIFO is full after every tick, and `sink` takes the data when it
was full before. -/

#guard Driver.exec ["verilog", "--flatten", "fifoPipe"] == { out := r#"// The design fifoPipe, compiled by Tuna. One tick of a clock is one rising edge.
module fifoPipe (
  input logic clk
);

  // State
  logic q_valid = 1'b0;
  logic [7:0] q_data = 8'h00;
  logic [7:0] counter = 8'h00;
  logic [7:0] sink = 8'h00;

  // Logic
  wire [7:0] counter_next = counter + 8'h01;
  wire [7:0] sink_next = q_valid ? q_data : sink;

  // Updates
  always_ff @(posedge clk) begin
    q_valid <= 1'b1;
    q_data <= counter;
    counter <= counter_next;
    sink <= sink_next;
  end
endmodule
"# }

-- `enq_deq` always aborts, at its second call on `q`'s token, so nothing
-- ever changes.
#guard Driver.exec ["verilog", "fjfjViolation", "--flatten"] == { out := r#"// The design fjfjViolation, compiled by Tuna. One tick of a clock is one rising edge.
module fjfjViolation (
  input logic clk
);

  // State
  logic q_valid = 1'b0;
  logic [7:0] q_data = 8'h00;
endmodule
"# }

-- Every example compiles once flattened, and every wire is read.
#guard designs.all fun D => D.flatten.toVerilog.isSome
#guard designs.all fun D => (D.flatten.toVerilog.map unusedWires).getD [] == []
-- A design without sub-modules is its own flattening, and prints the same.
#guard designs.all fun D => !D.top.isFlat || D.flatten.toVerilog == D.toVerilog

end
