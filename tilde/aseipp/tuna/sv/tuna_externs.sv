// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The SystemVerilog modules of the library's externs (Tuna/Externs.lean), one
// per extern and named as it (`bram`'s `tuna_bram`), which `tuna verilog`
// instantiates for every instance of a library extern and appends with
// `--externs`. Each is a direct transcription of the extern's Lean
// specification, its `Denot`: the same state, the same results, the commit in
// the same order. A module of an extern generic in its widths has them as
// parameters, which an instance sets (`#(.ADDR(9), .DATA(8))`), and a block
// RAM's has the `$readmemh` file of its image (`INIT_FILE`, `tuna images`).
//
// The ports (`Tuna.Verilog.libraryPorts`): `clk`, the instance's clock; `rst`,
// synchronous and active high, the OR of the design's synchronous resets on
// that clock, and `arst`, asynchronous and active high, the OR of its
// asynchronous ones, since a reset reaches an instance only if it is declared
// on the instance's clock, as in the semantics; per value method `m`, `m_arg`
// (left out when `m` takes unit) and `m_ret`; per action method `m`,
// `m_rdy_arg` (left out for unit) and `m_rdy`, whether `m` would accept that
// argument, then `m_en` and `m_arg` (left out for unit), the call the cycle
// commits. Results and readiness are functions of the state the cycle started
// in, never of the cycle's calls. At a rising edge of `clk` a module applies
// the cycle's calls in method order, each to the state the one before left, a
// call that state refuses skipped (`ExternLog.apply`), then the extern's tick,
// then the reset if `rst` or `arst` is high, which puts the initial state back
// and so wins; `arst` also does so at once.
//
// This file is `Tuna.Externs.verilogFile`, which the `verilog-externs` test
// checks it against, with every module's ports. To change it, change that, and
// from the root of the repository print it again into this file, F:
//
//   buck2 run depot-tilde//aseipp/tuna:verilog-externs--bin -- print > F
//
// The modules are simulated with Verilator, cycle by cycle against the
// specifications, by the `rtl-dma-*`, `rtl-clockDomains-*`, `rtl-bramTest-*`
// and `rtl-bram-*` targets (notes/design.md, "Externs").

// tick (Externs.Tick.denot): the number of ticks of clk since the start or
// the last reset, modulo 2^32.
module tick (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic [31:0] count_ret
);
  // The state: the count, 0 at the start.
  logic [31:0] ticks = 32'h00000000;

  // count: the state.
  assign count_ret = ticks;

  // The commit: no calls to apply; the tick adds one, modulo 2^32; a reset
  // puts the initial state back, and wins: the asynchronous one at once and
  // at every edge while it is high, the synchronous one at an edge.
  always_ff @(posedge clk or posedge arst)
    if (arst) ticks <= 32'h00000000;
    else if (rst) ticks <= 32'h00000000;
    else ticks <= ticks + 32'h00000001;
endmodule

// random (Externs.Random.denot): Marsaglia's xorshift32 from 0x12345678, a
// step at every tick of clk. seed v replaces the state with v (with
// 0x12345678 if v is 0) before the tick of its cycle advances it.
module random (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic [31:0] value_ret,
  input  logic [31:0] seed_rdy_arg,
  output logic        seed_rdy,
  input  logic        seed_en,
  input  logic [31:0] seed_arg
);
  // Random.seed0: the state at the start, after a reset, and after seed 0.
  localparam logic [31:0] SEED0 = 32'h12345678;

  // Random.xorshift32: the shifts drop the bits that leave the word. The
  // result is assigned to the function's name, which Yosys reads, and not
  // returned, which it does not.
  function automatic logic [31:0] xorshift32(input logic [31:0] s);
    logic [31:0] t;
    t = s ^ (s << 13);
    t = t ^ (t >> 17);
    xorshift32 = t ^ (t << 5);
  endfunction

  // The state: the current number.
  logic [31:0] state = SEED0;

  // value: the state. seed accepts every argument, so its readiness does
  // not depend on seed_rdy_arg.
  assign value_ret = state;
  assign seed_rdy = 1'b1;

  // The commit: the cycle's seed, if called (ExternLog.apply), then the
  // tick, then the reset, which wins: the asynchronous one at once and at
  // every edge while it is high, the synchronous one at an edge.
  logic [31:0] seeded;
  assign seeded = seed_en ? (seed_arg == 32'h00000000 ? SEED0 : seed_arg) : state;
  always_ff @(posedge clk or posedge arst)
    if (arst) state <= SEED0;
    else if (rst) state <= SEED0;
    else state <= xorshift32(seeded);
endmodule

// ddr (Externs.Ddr.denot): a memory of 2^16 words of 32 bits behind a read
// queue of 4 and a write queue of 2, with a latency of 4 ticks of clk.
module ddr (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic        valid_ret,
  output logic [31:0] data_ret,
  output logic        deq_rdy,
  input  logic        deq_en,
  input  logic [15:0] read_rdy_arg,
  output logic        read_rdy,
  input  logic        read_en,
  input  logic [15:0] read_arg,
  input  logic [47:0] write_rdy_arg,
  output logic        write_rdy,
  input  logic        write_en,
  input  logic [47:0] write_arg
);
  // Ddr.latency, Ddr.readDepth and Ddr.writeDepth.
  localparam logic [2:0] LATENCY = 3'd4;
  localparam logic [2:0] READ_DEPTH = 3'd4;
  localparam logic [1:0] WRITE_DEPTH = 2'd2;

  // The state, Ddr.State with its lists as arrays and lengths: mem, every
  // entry (0 where none was written, as State.lookup reads it); the read
  // queue, oldest first, each read's data (rdata) and the ticks it has left
  // before it is ready (rleft, 0 when it is), rlen of them; the write queue,
  // the ticks each write has left (wleft), wlen of them. The places of a
  // queue at and above its length hold 0. At the start, as after a reset,
  // everything is 0: the memory and the queues are empty.
  logic [31:0] mem [0:65535] = '{default: 32'h00000000};
  logic [31:0] rdata [0:3] = '{default: 32'h00000000};
  logic [2:0] rleft [0:3] = '{default: 3'd0};
  logic [2:0] rlen = 3'd0;
  logic [2:0] wleft [0:1] = '{default: 3'd0};
  logic [1:0] wlen = 2'd0;

  // The results, of the state the cycle started in. State.response?: the
  // oldest read, if it is ready; valid says whether there is one, data is
  // its data or 0. The readiness of the action methods (State.deq,
  // State.read, State.write) depends on the queues only, not on the
  // arguments.
  logic response;
  assign response = rlen != 3'd0 && rleft[0] == 3'd0;
  assign valid_ret = response;
  assign data_ret = response ? rdata[0] : 32'h00000000;
  assign deq_rdy = response;
  assign read_rdy = rlen < READ_DEPTH;
  assign write_rdy = wlen < WRITE_DEPTH;

  // The commit (ExternLog.apply, then Ddr.denot's tick): the cycle's calls
  // in method order, deq, read, write, each applied to the state the one
  // before it left and skipped if that state refuses it, then the tick. The
  // n* variables are the state after each step; the memory is written at
  // the edge, which nothing after the write reads.
  logic [31:0] nrdata [0:3];
  logic [2:0] nrleft [0:3];
  logic [2:0] nrlen;
  logic [2:0] nwleft [0:1];
  logic [1:0] nwlen;
  logic mem_we;
  always_comb begin
    nrdata = rdata;
    nrleft = rleft;
    nrlen = rlen;
    nwleft = wleft;
    nwlen = wlen;
    mem_we = 1'b0;
    // deq (State.deq): drops the oldest read, if it is ready.
    if (deq_en && nrlen != 3'd0 && nrleft[0] == 3'd0) begin
      nrdata = '{nrdata[1], nrdata[2], nrdata[3], 32'h00000000};
      nrleft = '{nrleft[1], nrleft[2], nrleft[3], 3'd0};
      nrlen = nrlen - 3'd1;
    end
    // read a (State.read): if the read queue has room, the word at a as the
    // memory holds it before this cycle's write, ready LATENCY ticks later.
    if (read_en && nrlen < READ_DEPTH) begin
      nrdata[nrlen[1:0]] = mem[read_arg];
      nrleft[nrlen[1:0]] = LATENCY;
      nrlen = nrlen + 3'd1;
    end
    // write (a ++ d) (State.write): if the write queue has room, d at a (the
    // memory's write below), and the write in the queue for LATENCY ticks.
    if (write_en && nwlen < WRITE_DEPTH) begin
      mem_we = 1'b1;
      nwleft[nwlen[0]] = LATENCY;
      nwlen = nwlen + 2'd1;
    end
    // The tick (State.tick): every read a tick closer, down to 0, when it
    // is ready; every write a tick closer, and out of the queue if it had
    // one tick left (or none).
    for (int i = 0; i < 4; i++)
      if (nrleft[i] != 3'd0) nrleft[i] = nrleft[i] - 3'd1;
    begin : writes
      logic [2:0] kept [0:1];
      logic [1:0] k;
      kept = '{default: 3'd0};
      k = 2'd0;
      for (int i = 0; i < 2; i++)
        if (i < int'(nwlen) && nwleft[i] > 3'd1) begin
          kept[k[0]] = nwleft[i] - 3'd1;
          k = k + 2'd1;
        end
      nwleft = kept;
      nwlen = k;
    end
  end

  // The edge: the commit, then the reset, which puts the initial state back
  // (Ddr.denot's reset: the queues and the memory empty) and wins: the
  // asynchronous one at once and at every edge while it is high, the
  // synchronous one at an edge.
  always_ff @(posedge clk or posedge arst)
    if (arst) begin
      for (int a = 0; a < 65536; a++) mem[a] <= 32'h00000000;
      rdata <= '{default: 32'h00000000};
      rleft <= '{default: 3'd0};
      rlen <= 3'd0;
      wleft <= '{default: 3'd0};
      wlen <= 2'd0;
    end else if (rst) begin
      for (int a = 0; a < 65536; a++) mem[a] <= 32'h00000000;
      rdata <= '{default: 32'h00000000};
      rleft <= '{default: 3'd0};
      rlen <= 3'd0;
      wleft <= '{default: 3'd0};
      wlen <= 2'd0;
    end else begin
      if (mem_we) mem[write_arg[47:32]] <= write_arg[31:0];
      rdata <= nrdata;
      rleft <= nrleft;
      rlen <= nrlen;
      wleft <= nwleft;
      wlen <= nwlen;
    end
endmodule

// tuna_bram (Externs.Bram.denot): a block RAM of 2^ADDR words of DATA bits on
// clk, read-first: at an edge the output register takes the word at the
// address read, then the write, if any, replaces the word at its address. No
// reset reaches it: rst and arst are not read, as a block RAM has none. The
// words start as INIT_FILE says, a $readmemh file of every word (tuna images
// writes them so), or 0 without one; a ROM is an instance whose write_en is
// 1'b0.
module tuna_bram #(parameter int ADDR = 8, parameter int DATA = 32, parameter INIT_FILE = "") (
  input  logic                 clk,
  input  logic                 rst,
  input  logic                 arst,
  output logic [DATA-1:0]      read_resp_ret,
  input  logic [ADDR-1:0]      read_req_rdy_arg,
  output logic                 read_req_rdy,
  input  logic                 read_req_en,
  input  logic [ADDR-1:0]      read_req_arg,
  input  logic [ADDR+DATA-1:0] write_rdy_arg,
  output logic                 write_rdy,
  input  logic                 write_en,
  input  logic [ADDR+DATA-1:0] write_arg
);
  // The state: the words, and the output register, 0 at the start. The
  // initial block writes the words too, so the edge's block is an always,
  // not an always_ff, whose variables no other process may write. The file
  // gives every word: Yosys does not see words that a $readmemh after the
  // loop would write.
  logic [DATA-1:0] mem [0:(1<<ADDR)-1];
  logic [DATA-1:0] out = '0;
  initial
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    else for (int a = 0; a < (1 << ADDR); a++) mem[a] = '0;

  // read_resp: the output register. Neither action refuses.
  assign read_resp_ret = out;
  assign read_req_rdy = 1'b1;
  assign write_rdy = 1'b1;

  // The edge: the read takes the word before the write replaces it.
  always @(posedge clk) begin
    if (read_req_en) out <= mem[read_req_arg];
    if (write_en) mem[write_arg[ADDR+DATA-1:DATA]] <= write_arg[DATA-1:0];
  end
endmodule
