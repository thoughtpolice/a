// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The module of the extern `ring` of the `wideState` design of Test/Cpp.lean,
// as `wideState.ringDenot` defines it and Test/WideExterns.cpp implements it: a
// ring of 256 bits, which `peek` reads xored with the low 256 bits of its
// 300-bit argument, `push` shifts up by a word and xors its 192-bit argument
// into, refusing one whose top bit is set, and every tick adds 1 to. No reset
// changes it. The ports are those `tuna verilog` connects for an instance of an
// extern that is not the library's (`Verilog.ExtPort`).

module ring (
  input  logic         clk,
  input  logic         rst,
  input  logic         arst,
  input  logic [191:0] push_rdy_arg,
  output logic         push_rdy,
  input  logic [299:0] peek_arg,
  output logic [255:0] peek_ret,
  input  logic         push_en,
  input  logic [191:0] push_arg
);
  // The state, from 0x0123456789abcdef in every word.
  logic [255:0] state = {4{64'h0123456789abcdef}};

  // peek, and the readiness of push, of the state the cycle started in.
  assign peek_ret = state ^ peek_arg[255:0];
  assign push_rdy = ~push_rdy_arg[191];

  // The commit: the cycle's push, if called and accepted, then the tick.
  logic [255:0] pushed;
  assign pushed = push_en && !push_arg[191] ? (state << 64) ^ {64'h0, push_arg} : state;
  always_ff @(posedge clk) state <= pushed + 256'h1;
endmodule
