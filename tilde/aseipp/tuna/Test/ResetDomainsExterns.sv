// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The module of the `resetDomains` example's extern `accum`, as
// `Examples.resetDomains.accDenot` defines it and
// Test/ResetDomainsExterns.cpp implements it: an accumulator of bytes that
// `peek` reads and `add` adds to, modulo 256, which every reset puts back to 0,
// whatever its name, and which a tick does not change. Both instances, `accA`
// on `clkA` and `accB` on `clkB`, are instances of this one module: `clk` is
// the instance's clock, `rst` the OR of the synchronous resets of that clock
// and `arst` of the asynchronous ones, the resets that reach the instance in
// the semantics (`Verilog.ExtPort`).

module accum (
  input  logic       clk,
  input  logic       rst,
  input  logic       arst,
  output logic [7:0] peek_ret,
  input  logic [7:0] add_rdy_arg,
  output logic       add_rdy,
  input  logic       add_en,
  input  logic [7:0] add_arg
);
  // The state: the sum, 0 at the start.
  logic [7:0] sum = 8'h00;

  // peek: the sum. add accepts every argument.
  assign peek_ret = sum;
  assign add_rdy = 1'b1;

  // The commit: the cycle's add, if called, then the reset, which wins: the
  // asynchronous one at once and at every edge while it is high, the
  // synchronous one at an edge.
  always_ff @(posedge clk or posedge arst)
    if (arst) sum <= 8'h00;
    else if (rst) sum <= 8'h00;
    else if (add_en) sum <= sum + add_arg;
endmodule
