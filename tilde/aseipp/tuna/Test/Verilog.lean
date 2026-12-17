-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Verilog
public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the emitter while this module elaborates.
meta import Tuna.Backend.Verilog
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# The SystemVerilog emitter

Designs compiled and printed whole, compared with the text they should
read as: these goldens are where the emitter's output is judged. Kôika's
`collatzEhr` is one register and its two rules' data path, and `collatz`
the one-hot merge of its two writes; `io` shows
the ports of methods; `twoClocks` a synchronous and an asynchronous
reset; `pipeline` externs, and a register whose name is a reserved word,
as are three of a design file here; and three designs of this file an extern with an action method, a module
with all its methods in its schedule, and an extern with a port for a
reset of its clock. Then the instances of the library's externs, which
are instances of the library's modules (`dma`), what does not compile
for them, ports told apart by what they carry, and `--externs`. Then checks of every design: which compile,
and that every wire declared is used; and the designs with sub-modules,
flattened. Last, every rule's fire wire, the testbench that reads them
(`tuna testbench`), and the trace it is compared with (`tuna run
--rtl`).
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

-- A constant shifted by a constant folds as the IR's operators do, an
-- amount of many bits shifting everything out (`Binop.eval_shl`).
#guard Verilog.fold .shl 8 [(8, 0xff), (200, 2 ^ 199)] == some 0
#guard Verilog.fold .shl 8 [(8, 0x0f), (4, 4)] == some 0xf0
-- The operators keep their parameters (a repetition its count), and
-- operands of other widths than the operator's type are not folded.
#guard Verilog.fold (.repeat 3) 6 [(2, 0b10)] == some 0b101010
#guard Verilog.fold .sext 8 [(4, 0x8)] == some 0xf8
#guard Verilog.fold .concat 12 [(4, 0xa), (8, 0x5c)] == some 0xa5c
#guard Verilog.fold .add 8 [(8, 0xff), (4, 1)] == none
#guard Verilog.fold .eq 8 [(8, 1), (8, 1)] == none

/-! ## Designs -/

-- Kôika §2.3: `n0` is what `multiply` reads through port 1, `divide`'s
-- write or `r`; the next value is `multiply`'s write or that.
#guard collatzEhr.design.toVerilog.toOption == some r#"// The design collatzEhr, compiled by Tuna. One tick of a clock is one rising edge.
module collatzEhr (
  input logic clk
);

  // State
  logic [7:0] r = 8'h07;

  // Logic
  wire [7:0] n0 = ~r[0] ? (r >> 8'h01) : r;
  wire [7:0] r_next = n0[0] ? ((8'h03 * n0) + 8'h01) : n0;
  wire divide_fired = 1'b1;
  wire multiply_fired = 1'b1;

  // Updates
  always_ff @(posedge clk) r <= r_next;
endmodule
"#

-- `collatz` writes `r` through port 0 in both rules, and at most one of
-- the writes survives a cycle: `r`'s data is the OR of the two, each
-- gated by its rule's write, not a multiplexer of one over the other
-- (`HwLog.mergeGated`). One of the two writes in every cycle: `divide`
-- where `multiply`, which fires on an odd `r`, does not, which the netlist
-- finds under what each operand of the choice of `r`'s next value says of
-- the others (*SystemVerilog* of the notes).
#guard ((Driver.exec ["verilog", "collatz"]).out.splitOn "\n").filter
    (·.startsWith "  wire [7:0] r_next") ==
  ["  wire [7:0] r_next = (~multiply_fired ? (r >> 8'h01) : 8'h00) | " ++
    "(multiply_fired ? ((8'h03 * r) + 8'h01) : 8'h00);"]

-- `get` reads `put`'s write through port 1, and `bump` adds one to it.
-- Both methods always succeed.
#guard io.design.toVerilog.toOption == some r#"// The design io, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire bump_fired = 1'b1;

  // Updates
  always_ff @(posedge clk) v <= v_next;
endmodule
"#

-- `rstA` is synchronous and `rstB` asynchronous.
#guard twoClocks.design.toVerilog.toOption == some r#"// The design twoClocks, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire countA_fired = 1'b1;
  wire sync2_fired = 1'b1;
  wire sync1_fired = 1'b1;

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
#guard pipeline.design.toVerilog.toOption == some r#"// The design pipeline, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire do_f2_fired = ~empty;
  wire [7:0] out_next = do_f2_fired ? f2_apply_ret : out;
  wire feed_pipeline_fired = 1'b1;
  wire do_f1_fired = 1'b1;

  // Externs
  input_stream input_stream (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
    .apply_arg(clock),
    .apply_ret(input_stream_apply_ret)
  );
  f1 f1 (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
    .apply_arg(input_stream_apply_ret),
    .apply_ret(f1_apply_ret)
  );
  f2 f2 (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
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

/-- A design file whose registers are named by reserved words of
SystemVerilog that are not Verilog's: `new`, `logic` and `this`. -/
def keywordRegs : String :=
  "design keywords\n" ++
    "module top @(clk) : {}\n" ++
    "  reg new : bits 8 @clk = 0x01#8\n" ++
    "  reg logic : bits 8 @clk = 0x02#8\n" ++
    "  reg this : bits 8 @clk = 0x00#8\n" ++
    "  rule step @clk =\n" ++
    "    new.wr0(new.rd0 + logic.rd0);\n" ++
    "    logic.wr0(this.rd0);\n" ++
    "    this.wr0(new.rd0)\n" ++
    "  schedule clk = [step]\n"

-- Every reserved word of IEEE 1800-2017 gets a `_` after it (`keywords`),
-- so that `new` is `new_` and its next value `new__next`.
#guard Verilog.keywords.length == 248
#guard Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok keywordRegs)] == { out := r#"// The design keywords, compiled by Tuna. One tick of a clock is one rising edge.
module keywords (
  input logic clk
);

  // State
  logic [7:0] new_ = 8'h01;
  logic [7:0] logic_ = 8'h02;
  logic [7:0] this_ = 8'h00;

  // Logic
  wire [7:0] new__next = new_ + logic_;
  wire step_fired = 1'b1;

  // Updates
  always_ff @(posedge clk) begin
    new_ <= new__next;
    logic_ <= this_;
    this_ <= new_;
  end
endmodule
"# }
#guard ["uwire", "interconnect", "s_until_with", "accept_on", "bufif1", "pulsestyle_onevent"].all
  fun w => Verilog.sanitize w == w ++ "_"
#guard Verilog.sanitize "news" == "news"

namespace accum

/-- An accumulator: `peek` reads it, `add` adds to it. -/
def iface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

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
  iface := .onClocks ["clk"]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

end accum

namespace fifoTop

/-- `fifo1`'s interface with a synchronous reset port, `rst`. -/
def ports : Interface := { fifo1.iface with resets := [⟨"rst", "clk", .sync, .high⟩] }

open fifo1 in
/-- `fifo1`'s body, its schedule `[canDeq; first; deq; canEnq; enq]`. -/
def body : Body scope where
  iface := ports
  rules := []
  values := (ValueBodies.cons first (.cons canEnq (.cons canDeq .nil)) :
    ValueBodies scope iface.values).get
  actions := (ActionBodies.cons deq (.cons enq .nil) : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk" [.valueAt 2, .valueAt 0, .actionAt 0, .valueAt 1, .actionAt 1]

/-- The FIFO as a design, with a synchronous reset. -/
def design : Design where
  name := "fifo"
  iface := ports
  top := .node' body
    (.cons "valid" (.reg { fifo1.valid with reset := some "rst" })
      (.cons "data" (.reg fifo1.data) .nil))

end fifoTop

-- `add_one` fires when the extern accepts `add(1)`. The design's module
-- would have the extern's name, so it is `accum_top`.
#guard accum.design.toVerilog.toOption == some r#"// The design accum, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire look_fired = 1'b1;
  wire add_seen_fired = 1'b0;
  wire add_one_fired = acc_add_rdy;

  // Externs
  accum acc (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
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
#guard fifoTop.design.toVerilog.toOption == some r#"// The design fifo, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire n0 = ~deq_en & valid;
  assign canEnq_ret = ~n0;
  wire valid_next = enq_en | n0;
  wire [7:0] data_next = (enq_en & canEnq_ret) ? enq_arg : data;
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

/-- An accumulator on `clk`, connected to `rst`: `peek` reads it, `add`
adds to it. -/
def iface : Interface :=
  ⟨["clk"], [⟨"rst", "clk", .sync, .high⟩], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- Where `look` copies the accumulator. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[look; add_one]` on `clk`. -/
def body : Body scope :=
  .noMethodsOn ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .async, .high⟩]
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_one", "clk", .act 0 0 (.const 1)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over the accumulator and a register, with the resets `rst`
on `clk` and `rst2` on `clk2`. -/
def design : Design where
  name := "resetAcc"
  iface := .onClocks ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .async, .high⟩]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

end resetAcc

-- An extern instance gets a port for each of its reset ports, as it gets
-- one for each of its clocks: `rst`, and not `rst2`, which it is not
-- connected to and which reaches it in the semantics neither.
#guard resetAcc.design.toVerilog.toOption == some r#"// The design resetAcc, compiled by Tuna. One tick of a clock is one rising edge.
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
  wire look_fired = 1'b1;
  wire add_one_fired = acc_add_rdy;

  // Externs
  accum acc (
    .clk(clk),
    .rst(rst),
    .arst(1'b0),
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

-- On two clocks with a synchronous and an asynchronous reset each
-- (`resetDomains`), each accumulator's instance gets its clock and both of
-- its resets, and none of the other clock's, on ports named by what they
-- carry, so that both are instances of one module `accum`.
#guard match resetDomains.design.toVerilog with
  | .ok v =>
    let ls := v.splitOn "\n"
    let ports (inst : String) : List String :=
      ((ls.dropWhile (· != s!"  accum {inst} (")).drop 1).take 4
    ports "accA" ==
        ["    .clk(clkA),", "    .rst(rstA),", "    .arst(arstA),", "    .add_rdy_arg(8'h01),"] &&
      ports "accB" ==
        ["    .clk(clkB),", "    .rst(rstB),", "    .arst(arstB),", "    .add_rdy_arg(8'h02),"]
  | .error _ => false

-- Resets read as values (`resetLevels`, flattened, as it compiles): a
-- reset's level has no storage and no name of its own; every read of it,
-- the top's and the former sub-module's (`q.rst`), is the design's port of
-- the reset, which the environment holds at the level. `held`, on `slow`,
-- reads `arst`'s across the domains.
#guard resetLevels.design.flatten.toVerilog.toOption == some r#"// The design resetLevels, compiled by Tuna. One tick of a clock is one rising edge.
module resetLevels (
  input logic clk,
  input logic slow,
  input logic rst,
  input logic arst,
  output logic [1:0] levels_ret,
  output logic levels_ok
);

  // State
  logic [7:0] count = 8'h00;
  logic inReset = 1'b0;
  logic inAsync = 1'b0;
  logic held = 1'b0;

  // Logic
  wire [7:0] count_next = count + 8'h01;
  assign levels_ret = {rst, arst};
  assign levels_ok = 1'b1;
  wire tally_fired = 1'b1;
  wire record_fired = 1'b1;
  wire hold_fired = 1'b1;

  // Updates
  always_ff @(posedge clk)
    if (rst) count <= 8'h00;
    else count <= count_next;
  always_ff @(posedge clk) begin
    inReset <= rst;
    inAsync <= arst;
  end
  always_ff @(posedge slow) held <= arst;
endmodule
"#

/-! ## The library's externs

An instance of a library extern (`Externs.findIn`) is one of the library's
module (`sv/tuna_externs.sv`, whose ports `Test/VerilogExterns.lean`
checks): `clk` is the design's clock of the instance, here `sys`, `rst`
the design's synchronous reset on it, `arst` its asynchronous ones, of
which it has none, and every port of the module is connected, the `valid`
that `dma` never reads left open. -/

-- `dma`, on the clock `sys`.
#guard dma.design.toVerilog.toOption == some r#"// The design dma, compiled by Tuna. One tick of a clock is one rising edge.
module dma (
  input logic sys,
  input logic rst,
  output logic [31:0] checksum_ret,
  output logic checksum_ok
);

  // State
  logic [2:0] raddr = 3'h0;
  logic [2:0] waddr = 3'h0;
  logic [31:0] sum = 32'h00000000;
  logic [7:0] count = 8'h00;

  // Extern results
  wire mem_read_rdy;
  wire mem_write_rdy;
  wire mem_deq_rdy;
  wire [31:0] mem_data_ret;
  wire [31:0] t_count_ret;
  wire [31:0] rng_value_ret;
  wire rng_seed_rdy;

  // Logic
  wire [15:0] n0 = {13'h0000, raddr};
  wire [2:0] raddr_next = mem_read_rdy ? (raddr + 3'h1) : raddr;
  wire [47:0] n1 = {{13'h0000, waddr}, (t_count_ret ^ rng_value_ret)};
  wire [2:0] waddr_next = mem_write_rdy ? (waddr + 3'h1) : waddr;
  wire n2 = rng_value_ret[0];
  wire drain_fired = ~n2 | mem_deq_rdy;
  wire mem_deq_en = mem_deq_rdy & n2;
  wire [31:0] sum_next = mem_deq_en ? (sum + mem_data_ret) : sum;
  wire [7:0] count_next = mem_deq_en ? (count + 8'h01) : count;
  wire [15:0] mem_read_arg = mem_read_rdy ? n0 : 16'h0000;
  wire [47:0] mem_write_arg = mem_write_rdy ? n1 : 48'h000000000000;
  wire n3 = t_count_ret[3:0] == 4'hf;
  wire n4 = ~n3;
  wire n5 = ~mem_deq_en;
  wire reseed_fired = (n4 | rng_seed_rdy) & (n4 | n5);
  wire rng_seed_en = (rng_seed_rdy & n5) & n3;
  wire [31:0] rng_seed_arg = rng_seed_en ? sum : 32'h00000000;
  assign checksum_ret = sum;
  assign checksum_ok = 1'b1;
  wire reader_fired = mem_read_rdy;
  wire writer_fired = mem_write_rdy;

  // Externs
  ddr mem (
    .clk(sys),
    .rst(rst),
    .arst(1'b0),
    .valid_ret(),
    .data_ret(mem_data_ret),
    .deq_rdy(mem_deq_rdy),
    .deq_en(mem_deq_en),
    .read_rdy_arg(n0),
    .read_rdy(mem_read_rdy),
    .read_en(mem_read_rdy),
    .read_arg(mem_read_arg),
    .write_rdy_arg(n1),
    .write_rdy(mem_write_rdy),
    .write_en(mem_write_rdy),
    .write_arg(mem_write_arg)
  );
  tick t (
    .clk(sys),
    .rst(rst),
    .arst(1'b0),
    .count_ret(t_count_ret)
  );
  random rng (
    .clk(sys),
    .rst(rst),
    .arst(1'b0),
    .value_ret(rng_value_ret),
    .seed_rdy_arg(sum),
    .seed_rdy(rng_seed_rdy),
    .seed_en(rng_seed_en),
    .seed_arg(rng_seed_arg)
  );

  // Updates
  always_ff @(posedge sys)
    if (rst) begin
      raddr <= 3'h0;
      waddr <= 3'h0;
      sum <= 32'h00000000;
      count <= 8'h00;
    end else begin
      raddr <= raddr_next;
      waddr <= waddr_next;
      sum <= sum_next;
      count <= count_next;
    end
endmodule
"#

/-- A design file whose rules ask `rng.seed` of two arguments, `a` and
`b`, from an instance of the extern `ext`. -/
def twoSeeds (ext : String) : String :=
  "design twoSeeds\n" ++
    "module top @(clk) : {}\n" ++
    "  reg a : bits 32 @clk = 0x00000001#32\n" ++
    "  reg b : bits 32 @clk = 0x00000002#32\n" ++
    s!"  extern rng = {ext} : \{ value value : unit -> bits 32 @clk; action seed : bits 32 @clk }" ++
    " @(clk)\n" ++
    "  rule s1 @clk =\n    rng.seed(a.rd0)\n  rule s2 @clk =\n    rng.seed(b.rd0)\n" ++
    "  schedule clk = [s1; s2]\n"

-- The library's module has one `seed_rdy_arg`, so asking `seed`'s
-- readiness of two arguments does not compile; an extern of another name
-- gets a port for each.
#guard Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok (twoSeeds "random"))] ==
  { err := "tuna: twoSeeds cannot be compiled: rng = random asks whether seed would accept 2 " ++
      "different arguments, and the library's module random has one port seed_rdy_arg for them\n",
    code := 2 }
#guard ((Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok (twoSeeds "myrandom"))]).out.splitOn
    "\n").filter (·.startsWith "    .seed_rdy") ==
  ["    .seed_rdy_arg_0(a),", "    .seed_rdy_0(rng_seed_rdy_0),", "    .seed_rdy_arg_1(b),",
   "    .seed_rdy_1(rng_seed_rdy_1),"]

/-- A design file with an instance of `myext`, whose value method `x_rdy`,
taking `arg`, has the name of the readiness of its action method `x`: `look`
reads `x_rdy`, and `put` calls `x` with what `look` wrote. -/
def rdyNamed (arg : String) : String :=
  "design rdy\nmodule top @(clk) : {}\n  reg seen : bits 8 @clk = 0x00#8\n" ++
    s!"  extern e = myext : \{ value x_rdy : {arg} -> bits 8 @clk; action x : bits 8 @clk }" ++
    " @(clk)\n" ++
    s!"  rule look @clk =\n    seen.wr0(e.x_rdy{if arg == "unit" then "" else "(0x01#8)"})\n" ++
    "  rule put @clk =\n    e.x(seen.rd1)\n  schedule clk = [look; put]\n"

-- The emitter knows a port by what it carries (`ExtPort`), not by its
-- name: `x_rdy`'s result is on `x_rdy_ret`, and the readiness of `x` on
-- `x_rdy_arg` and `x_rdy`, neither numbered as two calls of one method.
#guard Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok (rdyNamed "unit"))] == { out := r#"// The design rdy, compiled by Tuna. One tick of a clock is one rising edge.
module rdy (
  input logic clk
);

  // State
  logic [7:0] seen = 8'h00;

  // Extern results
  wire [7:0] e_x_rdy_ret;
  wire e_x_rdy;

  // Logic
  wire [7:0] e_x_arg = e_x_rdy ? e_x_rdy_ret : 8'h00;
  wire look_fired = 1'b1;
  wire put_fired = e_x_rdy;

  // Externs
  myext e (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
    .x_rdy_ret(e_x_rdy_ret),
    .x_rdy_arg(e_x_rdy_ret),
    .x_rdy(e_x_rdy),
    .x_en(e_x_rdy),
    .x_arg(e_x_arg)
  );

  // Updates
  always_ff @(posedge clk) seen <= e_x_rdy_ret;
endmodule
"# }
-- When `x_rdy` takes an argument too, its port and the readiness argument
-- of `x` would both be `x_rdy_arg`, which no module can have.
#guard Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok (rdyNamed "bits 8"))] ==
  { err := "tuna: rdy cannot be compiled: e = myext would have two ports named x_rdy_arg: " ++
      "the argument of value method x_rdy and the argument of the readiness of action method x\n",
    code := 2 }
-- Without the library, `dma`'s instances are externs like any other, with
-- the ports the design uses only.
/-- Whether `dma`, compiled without the library, has the line `l`. -/
def dmaAlone (l : String) : Bool :=
  ((dma.design.toVerilog []).toOption.map fun v => (v.splitOn "\n").contains l).getD false

#guard !dmaAlone "    .valid_ret()," && dmaAlone "    .data_ret(mem_data_ret),"

-- `--externs` appends the library's modules the design instantiates, in
-- the library's order, so that the text elaborates by itself; it changes
-- nothing for a design without them, and is an option of `verilog` only.
#guard Driver.exec ["verilog", "--externs", "dma"] ==
  { out := (Driver.exec ["verilog", "dma"]).out ++
      "\n// The library's modules that the design instantiates (sv/tuna_externs.sv).\n" ++
      String.join ([Externs.tick, Externs.random, Externs.ddr].map ("\n" ++ ·.verilog)) }
#guard (Driver.exec ["verilog", "--externs", "--flatten", "clockDomains"]).out.endsWith
  ("\n" ++ Externs.ddr.verilog)
#guard Driver.exec ["verilog", "--externs", "pipeline"] == Driver.exec ["verilog", "pipeline"]
#guard Driver.exec ["verilog", "--externs", "collatzEhr"] == Driver.exec ["verilog", "collatzEhr"]
#guard (Driver.exec ["print", "--externs", "dma"]).err.startsWith
  "tuna: --externs is an option of verilog only\n"

/-! ## Every design -/

/-- Every design of the registry and of this file. -/
def designs : List Design :=
  (all.map (·.design)) ++ [accum.design, fifoTop.design, resetAcc.design]

-- Every design compiles but the four whose top module has a sub-module.
#guard designs.all fun D =>
  D.toVerilog.toOption.isSome ==
    !["fifoPipe", "fifoPipe2", "fjfjViolation", "resetLevels"].contains D.name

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
-- update; or it is a rule's fire wire, `<rule>_fired`, which a testbench
-- reads (`Tuna.Testbench`).
#guard designs.all fun D =>
  ((D.toVerilog.toOption.map unusedWires).getD []).all (·.endsWith "_fired")
#guard unusedWires "  wire a = b;\n  wire c = a;\n" == ["c"]

/-! ## Memories

A memory's initial contents are every entry, in its declaration's
assignment pattern, or, when fewer, an `initial` block
that fills it with the most common value and writes the entries that
differ, by address (`Mem.image`), which Yosys reads as it does not read
`'{default: v, 3: x}`. Its write ports are then in an `always`, not an
`always_ff`, which slang rightly refuses for a variable that another
process writes. -/

/-- A design whose only state is `m`, which a rule writes. The bounds are
proved by hand, since `decide` cannot see through a variable `m`. -/
def memWith (m : Mem) : Design where
  name := "memWith"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := [("m", m.iface)])
      (.noMethods [⟨"fill", "clk", .act 0 0 (.const 0) Nat.zero_lt_one (by simp [Mem.iface])⟩]
        (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
      (.cons "m" (.mem m) .nil)

/-- The lines of `D`'s SystemVerilog that declare `m` and give it its
initial contents: the declaration, up to the end of its pattern, and the
`initial` block after it, if there is one. -/
def memDecl (D : Design) : List String :=
  let ls := (D.toVerilog.toOption.getD "").splitOn "\n"
  match ls.dropWhile (!·.startsWith "  logic [7:0] m ") with
  | [] => []
  | l :: rest =>
    let (decl, rest) :=
      if l.endsWith ";" then ([l], rest)
      else
        let body := rest.takeWhile (· != "  };")
        (l :: body ++ ["  };"], rest.drop (body.length + 1))
    match rest with
    | i :: more =>
      if i == "  initial begin" then decl ++ i :: more.takeWhile (· != "  end") ++ ["  end"]
      else if i.startsWith "  initial " then decl ++ [i]
      else decl
    | [] => decl

/-- 16 bytes: 0, but 0x10 at 3 and 0x22 at 9. -/
def sparse16 : Mem where
  addr := 4
  data := 8
  clock := "clk"
  init a := if a = 3 then 0x10 else if a = 9 then 0x22 else 0

#guard memDecl (memWith (.mk' 9 8 0x5a)) ==
  ["  logic [7:0] m [0:511];", "  initial for (int a = 0; a < 512; a++) m[a] = 8'h5a;"]
#guard memDecl (memWith sparse16) ==
  ["  logic [7:0] m [0:15];", "  initial begin", "    for (int a = 0; a < 16; a++) m[a] = 8'h00;",
   "    m[3] = 8'h10; m[9] = 8'h22;", "  end"]
-- Every entry when the entries that differ are as many: 4 entries, 3 of
-- them not the smallest of the most common.
#guard memDecl (memWith { addr := 2, data := 8, clock := "clk", init := fun a => a.setWidth 8 }) ==
  ["  logic [7:0] m [0:3] = '{8'h00, 8'h01, 8'h02, 8'h03};"]
-- Four writes a line.
#guard memDecl (memWith { sparse16 with addr := 5, init := fun a => if a.toNat % 3 = 0 then 1 else 0 }) ==
  ["  logic [7:0] m [0:31];", "  initial begin", "    for (int a = 0; a < 32; a++) m[a] = 8'h00;",
   "    m[0] = 8'h01; m[3] = 8'h01; m[6] = 8'h01; m[9] = 8'h01;",
   "    m[12] = 8'h01; m[15] = 8'h01; m[18] = 8'h01; m[21] = 8'h01;",
   "    m[24] = 8'h01; m[27] = 8'h01; m[30] = 8'h01;", "  end"]
-- The loop's variable is fresh, so that it hides no name of the design.
#guard ((Driver.exec ["verilog", "t.tuna"] [("t.tuna", .ok ("design d\n" ++
    "module top @(clk) : {}\n" ++
    "  reg a : bits 8 @clk = 0\n" ++
    "  mem m : [bits 2] bits 8 @clk = 0x05#8\n" ++
    "  rule r @clk =\n" ++
    "    a.wr0(m.rd0(slice[0,2](a.rd0)))\n" ++
    "  schedule clk = [r]\n"))]).out.splitOn "\n").contains
  "  initial for (int a_1 = 0; a_1 < 4; a_1++) m[a_1] = 8'h05;"
-- 0-bit entries have no state.
#guard ((memWith (.mk' 3 0 0)).toVerilog.toOption.getD "").splitOn "\n" |>.contains
  "  // m: 0 bits, no state"

/-! ## The program -/

#guard Driver.exec ["verilog", "memFwd"] == { out := memFwd.design.toVerilog.toOption.get! }
#guard (Driver.exec ["verilog", "--no-opt", "fifoPipe"]).code == 2
#guard (Driver.exec ["verilog", "--no-opt", "fifoPipe"]).err.startsWith
  "tuna: fifoPipe cannot be compiled"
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
  wire consume_fired = q_valid;
  wire produce_fired = 1'b1;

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

  // Logic
  wire enq_deq_fired = 1'b0;
endmodule
"# }

-- Every example compiles once flattened, and every wire is read.
#guard designs.all fun D => D.flatten.toVerilog.toOption.isSome
#guard designs.all fun D =>
  ((D.flatten.toVerilog.toOption.map unusedWires).getD []).all (·.endsWith "_fired")
-- A design without sub-modules is its own flattening, and prints the same.
#guard designs.all fun D => !D.top.isFlat || D.flatten.toVerilog.toOption == D.toVerilog.toOption

/-! ## Fire wires and the testbench

Every rule's `fire` is a wire `<rule>_fired`, in every design, which
the testbench of `tuna testbench` reads (`Tuna.Testbench`), by the names
the emitter chose (`Verilog.Emitted`), as Verilator writes them in C++. -/

-- Every rule of a clock's schedule has its wire: the rules the semantics
-- says fired or failed in a tick of the clock.
#guard designs.all fun D =>
  let F := D.flatten
  match F.emitVerilog with
  | .ok E => (Stimulus.run .fjfj Externs.oracle F (Stimulus.cycles F 1)).all fun
    | .tick _ c _ r _ =>
      let wires := ((E.schedules.find? (·.clock == c)).map (·.fired.map (·.1))).getD []
      let rules := r.fired.fired ++ r.fired.failed.map (·.1)
      wires.length == rules.length && rules.all wires.contains
    | .async _ _ => true
  | .error _ => false
#guard designs.all fun D =>
  match D.flatten.emitVerilog with
  | .ok E => (E.schedules.flatMap (·.fired)).all fun (_, w) =>
      (E.text.splitOn "\n").any (·.startsWith s!"  wire {w} = ")
  | .error _ => false

-- Verilator encodes `__` in C++ names, and nothing else the emitter prints.
#guard Testbench.verilatorName "a__b" == "a___05Fb"
#guard Testbench.verilatorName "q___r" == "q___05F_r"
#guard Testbench.verilatorName "_x" == "_x" && Testbench.verilatorName "new_" == "new_"

/-- The lines of `tuna testbench` of an example. -/
def benchLines (args : List String) : List String :=
  (Driver.exec ("testbench" :: args)).out.splitOn "\n"

-- The program is the C++ simulator's prelude, verbatim, and its `describe()`.
#guard (Driver.exec ["testbench", "io"]).out.contains Cpp.prelude
#guard (Driver.exec ["testbench", "io"]).out.contains (joinLines (Cpp.describeCode io.design))
-- A tick of `io`: the input and its enable, the rule's wire and the
-- outputs before the edge, then the edge; the state by path.
#guard ["    top.put_en = e.driven[0];", "    top.put_arg = word(e.in_args[0], 0);",
    "      if (r.io__DOT__bump_fired) std::printf(\" %s\", \"bump\"); else failed += \" bump\";",
    "      if (top.get_ok) std::printf(\"; %s = %s\", \"get\", " ++
      "hex(uint64_t(top.get_ret), 8).c_str());",
    "      if (e.driven[0]) std::printf(top.put_ok ? \"; %s ok\" : \"; %s failed\", \"put\");",
    "      top.clk = 1;",
    "    std::printf(\"  %s = %s\\n\", \"v\", hex(uint64_t(r.io__DOT__v), 8).c_str());"].all
  (benchLines ["io"]).contains
-- `twoClocks`: the levels of a tick's resets are set before its circuits are
-- read, the synchronous reset of `clkA` to whether the tick asserts it, the
-- asynchronous one of `clkB` low unless it does; that one rises after the
-- edge of its clock, and as an event alone, and stays high.
#guard ["      top.rstA = e.asserted[0];", "      if (!e.asserted[1]) top.rstB = 0;",
    "      top.rstB = e.asserted[1];", "    if (i == 1) { top.rstB = 1; top.eval(); }"].all
  (benchLines ["twoClocks"]).contains
-- `dma`: the registers, and no line for the externs, whose modules keep
-- their state in their own form.
#guard ((benchLines ["--flatten", "dma"]).filter (·.startsWith "    std::printf(\"  %s = %s")).length ==
  4
-- What does not compile has no testbench, with `tuna verilog`'s message.
#guard (Driver.exec ["testbench", "--no-opt", "fifoPipe"]).err.startsWith
  "tuna: fifoPipe cannot be compiled"
#guard (Driver.exec ["testbench", "fifoPipe", "--flatten"]).code == 0

-- `tuna run --rtl` is the plain trace without what the RTL cannot show:
-- the reasons of failures and the state of externs.
#guard (Driver.exec ["run", "--rtl", "aborts", "1"]).out ==
  "initial\n  r = 0x0#2\n  s = 0x0#2\ntick 1 clk: fired; failed aborts\n  r = 0x0#2\n  s = 0x0#2\n"
#guard Driver.exec ["run", "--plain", "--rtl", "aborts", "1"] ==
  Driver.exec ["run", "--rtl", "aborts", "1"]
#guard ((Driver.exec ["run", "--rtl", "--flatten", "dma", "3"]).out.splitOn "\n").all fun l =>
  !l.startsWith "  mem = " && !l.startsWith "  t = " && !l.startsWith "  rng = "
-- Without externs or failures, the two traces are one.
#guard Driver.exec ["run", "--rtl", "io", "8"] == Driver.exec ["run", "--plain", "io", "8"]

end
