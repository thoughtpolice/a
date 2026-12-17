// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The modules of the `pipeline` example's externs, as `Examples.pipeline.table`
// defines them and Test/PipelineExterns.cpp implements them: functions on
// bytes, of no state, which no tick or reset changes. The input stream is the
// identity on the cycle count, `f1` adds one and `f2` doubles, modulo 256. The
// ports are those `tuna verilog` connects for an instance of an extern that is
// not the library's (`Verilog.ExtPort`): the instance's clock and resets, which
// a function does not read, and `apply_arg` and `apply_ret`, the value method
// `apply`.

module input_stream (
  input  logic       clk,
  input  logic       rst,
  input  logic       arst,
  input  logic [7:0] apply_arg,
  output logic [7:0] apply_ret
);
  assign apply_ret = apply_arg;
endmodule

module f1 (
  input  logic       clk,
  input  logic       rst,
  input  logic       arst,
  input  logic [7:0] apply_arg,
  output logic [7:0] apply_ret
);
  assign apply_ret = apply_arg + 8'h01;
endmodule

module f2 (
  input  logic       clk,
  input  logic       rst,
  input  logic       arst,
  input  logic [7:0] apply_arg,
  output logic [7:0] apply_ret
);
  assign apply_ret = apply_arg * 8'h02;
endmodule
