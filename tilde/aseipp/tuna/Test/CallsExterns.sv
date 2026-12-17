// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The module of the extern `acc` of the `calls` design of Test/Cpp.lean, as
// `calls.accDenot` defines it and Test/CallsExterns.cpp implements it: an
// accumulator of bytes, which `peek` reads, `clear` empties and `add` adds to
// unless the sum would overflow, and which counts the ticks it sees, of both
// clocks, which `ticks` reads, modulo 256. Its ports are those `tuna verilog`
// connects for the instance in this design (`Verilog.ExtPort`): its methods are
// on two clocks, `clk` (clock 0) and `clkB` (clock 1), each with its clock,
// the OR of its synchronous resets and of its asynchronous ones; `rstSum`, the
// synchronous reset of `clk`, is `rst_0`, and `rstTicks`, the asynchronous one
// of `clkB`, is `arst_1`. The specification resets the sum at `rstSum` and the
// ticks at `rstTicks`, so the resets of clock 0 reset the sum and those of
// clock 1 the ticks. The design asks the readiness of `add` with two
// arguments, so it has two readiness ports for it, numbered.

module acc (
  input  logic       clk_0,
  input  logic       rst_0,
  input  logic       arst_0,
  input  logic       clk_1,
  input  logic       rst_1,
  input  logic       arst_1,
  output logic [7:0] peek_ret,
  output logic       clear_rdy,
  input  logic [7:0] add_rdy_arg_0,
  output logic       add_rdy_0,
  input  logic [7:0] add_rdy_arg_1,
  output logic       add_rdy_1,
  output logic [7:0] ticks_ret,
  input  logic       clear_en,
  input  logic       add_en,
  input  logic [7:0] add_arg
);
  // The state: the sum and the ticks seen, 0 at the start.
  logic [7:0] sum = 8'h00;
  logic [7:0] ticks = 8'h00;

  // peek and ticks: the state. clear accepts every call, and add an argument
  // that does not overflow the sum, both of the state the cycle started in.
  assign peek_ret = sum;
  assign ticks_ret = ticks;
  assign clear_rdy = 1'b1;
  assign add_rdy_0 = {1'b0, sum} + {1'b0, add_rdy_arg_0} <= 9'h0ff;
  assign add_rdy_1 = {1'b0, sum} + {1'b0, add_rdy_arg_1} <= 9'h0ff;

  // The calls of a tick of clk_0, in method order: clear, then add, each to
  // the state the one before left, add skipped if it would overflow there.
  logic [7:0] cleared;
  logic [8:0] added;
  assign cleared = clear_en ? 8'h00 : sum;
  assign added = {1'b0, cleared} + {1'b0, add_arg};

  // The sum, on clk_0: the calls, then the resets of clk_0, which win.
  always_ff @(posedge clk_0 or posedge arst_0)
    if (arst_0) sum <= 8'h00;
    else if (rst_0) sum <= 8'h00;
    else if (add_en && added <= 9'h0ff) sum <= added[7:0];
    else sum <= cleared;

  // The ticks, of both clocks: one more at each, then the resets of clk_1,
  // which win, the asynchronous one at once and at every edge of clk_1
  // while it is high, the synchronous one at an edge of clk_1 (it is never
  // driven here). An edge of clk_0 counts whatever the resets of clk_1,
  // which reach the ticks only at once and at the ticks of clk_1, though
  // the asynchronous one's port stays high until the next of them (its
  // level). A register on two clocks, for simulation only, as the
  // specification is.
  always_ff @(posedge clk_0 or posedge clk_1 or posedge arst_1)
    if (arst_1 && !clk_0) ticks <= 8'h00;
    else if (rst_1 && clk_1) ticks <= 8'h00;
    else ticks <= ticks + 8'h01;
endmodule
