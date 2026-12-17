-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
-- Lets `#guard` parse, elaborate and run designs while this module
-- elaborates.
meta import Tuna.Driver

/-!
# Reset polarity

A reset port has a polarity, the level of its wire at which it is asserted
(`Polarity`, `notes/design.md`, "Interfaces"): `examples/lowReset.tuna`,
whose text is `lowText` (the test's program checks that the file is it),
has an asynchronous and a synchronous active-low reset. Polarity is the
wire's and not the reset's: the elaborator reads it, the printer writes it,
a sub-module's reset bound to one of the other polarity is a problem, and
the trace is the same as with active-high resets; the SystemVerilog takes
the ports as they are (`negedge rst_n`, `if (!srst_n)`, a level read as
`~rst_n`, an extern given `~rst_n`) and the testbench drives them so.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Driver

/-- `examples/lowReset.tuna`. -/
def lowText : String := r#"// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// Active-low resets (notes/design.md, "Interfaces", polarity): `rst_n`, an
// asynchronous reset, and `srst_n`, a synchronous one, both asserted at 0.
// Polarity is how the wire carries a reset, not what the reset does: the
// semantics, the stimulus and the trace speak of a reset being asserted, and
// the trace is that of the same design with active-high resets. The
// SystemVerilog takes the ports as they are, `negedge rst_n` and
// `if (!rst_n)`, reads the levels of `rst_n` and `srst_n` as `~rst_n` and
// `~srst_n`, and gives the library's `tick`, whose `arst` is active high,
// `~rst_n`.

design lowReset
module top @(clk, rst_n : async low @clk, srst_n : sync low @clk) : {
    value count : unit -> bits 8 @clk;
    value slow : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value inReset : unit -> bool @clk;
    value inSync : unit -> bool @clk }
  reg a : bits 8 @clk = 0 reset rst_n
  reg b : bits 8 @clk = 0 reset srst_n
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, rst_n)
  reset arst = rst_n
  reset srst = srst_n
  rule step @clk =
    a.wr0(a.rd0 + 1);
    b.wr0(b.rd0 + 2)
  method count(arg) =
    a.rd0
  method slow(arg) =
    b.rd0
  method ticks(arg) =
    t.count
  method inReset(arg) =
    arst.asserted
  method inSync(arg) =
    srst.asserted
  schedule clk = [value count; value slow; value ticks; value inReset; value inSync; step]
"#

/-- `stimuli/lowReset.stim`. -/
def lowStim : String := r#"# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# `lowReset` (examples/lowReset.tuna): active-low resets asserted by name, as
# any other. `srst_n` puts `b` back at the edge of the tick that asserts it,
# and its level reads 1 in that tick; `rst_n` asserted at a tick puts `a` and
# `t` back at its edge, its level read 0 before it; `async rst_n` puts them
# back at once, between ticks, until the next tick releases it.
tick clk
tick clk
tick clk srst_n            # inSync reads 1; b back to 0 at the edge
tick clk
tick clk rst_n             # inReset reads 0; a and t back at the edge
tick clk                   # inReset reads 0: the tick releases rst_n
tick clk
async rst_n                # a and t back at once
tick clk                   # inReset reads 0 again
tick clk srst_n rst_n
tick clk
"#

/-- The example, elaborated. -/
def low? : Option Design := (Design.parse lowText).toOption

#guard low?.isSome
#guard low?.map (·.problems) == some []
-- The ports as elaborated: both active low.
#guard low?.map (·.resets.map fun r => (r.name, r.kind, r.polarity)) ==
  some [("rst_n", .async, .low), ("srst_n", .sync, .low)]
-- An extern's reset port is the module's of its name, active high: what the
-- extern sees is whether the reset is asserted.
#guard low?.map (·.externs.map fun (_, _, I, _) => I.resets) ==
  some [[⟨"rst_n", "clk", .async, .high⟩]]
-- `high` is the default, and written or not, it is the same port.
#guard (Design.parse (lowText.replace "srst_n : sync low @clk" "srst_n : sync high @clk")).toOption.map
    (·.resets.map (·.polarity)) == some [.low, .high]
#guard (Design.parse (lowText.replace "srst_n : sync low @clk" "srst_n : sync @clk")).toOption.map
    (·.resets.map (·.polarity)) == some [.low, .high]

/-! ## The printer

`low` is written after the kind, `high` never. -/

/-- `tuna print examples/lowReset.tuna`. -/
def printed : String := r#"design lowReset
module top @(clk, rst_n : async low @clk, srst_n : sync low @clk) : {
    value count : unit -> bits 8 @clk;
    value slow : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value inReset : unit -> bits 1 @clk;
    value inSync : unit -> bits 1 @clk }
  reg a : bits 8 @clk = 0x00#8 reset rst_n
  reg b : bits 8 @clk = 0x00#8 reset srst_n
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, rst_n)
  reset arst = rst_n
  reset srst = srst_n
  rule step @clk =
    a.wr0(a.rd0 + 0x01#8);
    b.wr0(b.rd0 + 0x02#8)
  method count(arg) =
    a.rd0
  method slow(arg) =
    b.rd0
  method ticks(arg) =
    t.count
  method inReset(arg) =
    arst.asserted
  method inSync(arg) =
    srst.asserted
  schedule clk = [value count; value slow; value ticks; value inReset;
      value inSync; step]
"#

#guard low?.map (·.toString ++ "\n") == some printed
-- It reads back as itself.
#guard (low?.bind fun D => (Design.parse D.toString).toOption).map (·.toString) ==
  low?.map (·.toString)
#guard ((Design.parse (lowText.replace "srst_n : sync low @clk" "srst_n : sync high @clk")).toOption.map
    (·.toString.splitOn "\n" |>.take 2)) ==
  some ["design lowReset", "module top @(clk, rst_n : async low @clk, srst_n : sync @clk) : {"]

/-! ## Errors and problems -/

/-- The example with `old` replaced by `new`, elaborated: its error,
`line:col: message`, or `ok`. -/
def errorWith (old new : String) : String :=
  match Design.parse (lowText.replace old new) with
  | .ok _ => "ok"
  | .error e => e.toString

#guard errorWith "srst_n : sync low @clk" "srst_n : sync lo @clk" ==
  "15:57: expected `@` and a clock, found `lo`"

/-- A sub-module whose reset port `r`, of the polarity `p`, is bound to the
top's active-low `rst_n`. -/
def boundText (p : String) : String :=
  "design sub\nmodule inner() @(c, r : sync" ++ p ++ " @c) : {}\n  reg n : bits 8 @c = 0 reset r\n" ++
    "  rule go @c =\n    n.wr0(n.rd0 + 1)\n  schedule c = [go]\n" ++
    "module top @(clk, rst_n : sync low @clk) : {}\n  inst q = inner() @(clk, rst_n)\n" ++
    "  schedule clk = [inst q]\n"

-- A sub-module's port is the wire of the reset it is bound to, so the two
-- polarities must agree, as their clocks and kinds do.
#guard (Design.parse (boundText "")).toOption.map (·.problems) ==
  some [.boundResetMismatch [] "q" "r" "rst_n"]
#guard (Design.parse (boundText " low")).toOption.map (·.problems) == some []
#guard (Problem.boundResetMismatch [] "q" "r" "rst_n").format.pretty ==
  "(top): instance q connects its reset r to rst_n, which is on another clock, of another " ++
    "kind or of another polarity"

/-! ## The trace

The trace does not see polarity: the example's is that of its twin with
active-high resets, by the semantics and by what the RTL shows. -/

/-- The example with its resets active high. -/
def highText : String := lowText.replace " low @clk" " @clk"

/-- The design files the driver is given. -/
def files : Files :=
  [("low.tuna", .ok lowText), ("high.tuna", .ok highText), ("low.stim", .ok lowStim)]

/-- The plain trace of the stimulus on `file`, with the given options. -/
def traceOf (opts : List String) (file : String) : String :=
  (exec (["run", "--plain"] ++ opts ++ [file, "--stimulus", "low.stim"]) files).out

#guard (Design.parse highText).toOption.map (·.resets.map (·.polarity)) == some [.high, .high]
#guard traceOf [] "low.tuna" == traceOf [] "high.tuna"
#guard traceOf ["--rtl"] "low.tuna" == traceOf ["--rtl"] "high.tuna"
#guard traceOf ["--no-opt"] "low.tuna" == traceOf [] "low.tuna"
-- `srst_n` is read in the tick that asserts it and resets `b` at its edge;
-- `rst_n` resets `a` and `t` at the edge of the tick that asserts it.
#guard ((traceOf [] "low.tuna").splitOn "\n").contains
  ("tick 3 clk [srst_n]: fired step; count = 0x02#8; slow = 0x04#8; ticks = 0x00000002#32; " ++
    "inReset = 0x0#1; inSync = 0x1#1")
#guard ((traceOf [] "low.tuna").splitOn "\n").contains "async rst_n"

/-! ## The SystemVerilog

The ports keep their names and their polarity: an active-low reset's
registers take `negedge rst_n` and `if (!rst_n)`, its level reads
`~rst_n`, and an extern's active-high `arst` is given `~rst_n`. -/

/-- `tuna verilog examples/lowReset.tuna`. -/
def verilogText : String := r#"// The design lowReset, compiled by Tuna. One tick of a clock is one rising edge.
module lowReset (
  input logic clk,
  input logic rst_n,
  input logic srst_n,
  output logic [7:0] count_ret,
  output logic count_ok,
  output logic [7:0] slow_ret,
  output logic slow_ok,
  output logic [31:0] ticks_ret,
  output logic ticks_ok,
  output logic inReset_ret,
  output logic inReset_ok,
  output logic inSync_ret,
  output logic inSync_ok
);

  // State
  logic [7:0] a = 8'h00;
  logic [7:0] b = 8'h00;

  // Extern results
  wire [31:0] t_count_ret;

  // Logic
  wire [7:0] a_next = a + 8'h01;
  wire [7:0] b_next = b + 8'h02;
  assign count_ret = a;
  assign count_ok = 1'b1;
  assign slow_ret = b;
  assign slow_ok = 1'b1;
  assign ticks_ret = t_count_ret;
  assign ticks_ok = 1'b1;
  assign inReset_ret = ~rst_n;
  assign inReset_ok = 1'b1;
  assign inSync_ret = ~srst_n;
  assign inSync_ok = 1'b1;
  wire step_fired = 1'b1;

  // Externs
  tick t (
    .clk(clk),
    .rst(1'b0),
    .arst(~rst_n),
    .count_ret(t_count_ret)
  );

  // Updates
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) a <= 8'h00;
    else a <= a_next;
  always_ff @(posedge clk)
    if (!srst_n) b <= 8'h00;
    else b <= b_next;
endmodule
"#

#guard (exec ["verilog", "low.tuna"] files).out == verilogText
-- The twin's is the same with the ports' other polarity.
#guard (exec ["verilog", "high.tuna"] files).out ==
  ((((verilogText.replace "negedge rst_n" "posedge rst_n").replace "!rst_n" "rst_n").replace "!srst_n"
    "srst_n").replace "~rst_n" "rst_n").replace "~srst_n" "srst_n"

/-- The lines of the example's testbench. -/
def testbenchLines (file : String) : List String :=
  ((exec ["testbench", file] files).out.splitOn "\n")

-- The testbench holds an active-low port at 1 while its reset is not
-- asserted, from before the model's first evaluation, and drives 0 to
-- assert it, at a tick and as an asynchronous reset.
#guard (testbenchLines "low.tuna").contains "      top.srst_n = !e.asserted[1];"
#guard (testbenchLines "low.tuna").contains "      if (!e.asserted[0]) top.rst_n = 1;"
#guard (testbenchLines "low.tuna").contains "      top.rst_n = !e.asserted[0];"
#guard (testbenchLines "low.tuna").contains "    if (i == 0) { top.rst_n = 0; top.eval(); }"
#guard (testbenchLines "low.tuna").contains "  t->start();"
#guard ["    top.rst_n = 1;", "    top.srst_n = 1;"].all (testbenchLines "low.tuna").contains
-- The twin's, active high, as every other design's.
#guard (testbenchLines "high.tuna").contains "      top.srst_n = e.asserted[1];"
#guard (testbenchLines "high.tuna").contains "    if (i == 0) { top.rst_n = 1; top.eval(); }"
#guard (testbenchLines "high.tuna").contains "  t->top.eval();"

/-! ## The C++ simulator

A reset is a flag, asserted or not, whatever its polarity: the model is
the twin's. -/

/-- The design's part of the example's model (`Cpp.designPart`). -/
def model : String := r#"
// The design's clocks and resets.
enum class clock_id { clk };
enum class reset_id { rst_n, srst_n };

// The resets asserted in a tick.
struct resets {
  bool rst_n = false;  // async on clk
  bool srst_n = false;  // sync on clk
};

// The environment's side of a tick: the argument of every output (value
// method) read, and whether every input (action method) is driven, and
// with what.
struct inputs {
  uint64_t count_arg = 0;
  uint64_t slow_arg = 0;
  uint64_t ticks_arg = 0;
  uint64_t inReset_arg = 0;
  uint64_t inSync_arg = 0;
};

// What a tick did: the rules that fired, those that failed and why, and
// what each output and input of the design returned.
struct report {
  std::vector<const char*> fired;
  std::vector<std::pair<const char*, const char*>> failed;
  std::array<value_out, 5> values{};
  std::array<action_out, 0> actions{};
  // Empties it for the next tick, keeping the vectors' storage.
  void clear() {
    fired.clear();
    failed.clear();
    values = {};
    actions = {};
  }
};

// The externs, to be implemented by overriding these methods. The defaults
// are stubs: a value method returns 0, every method succeeds and changes
// nothing, and the state prints as ().
struct externs {
  virtual ~externs() = default;
  // t: extern t = tick : { value count : unit -> bits 32 @clk }
  // The library's tick on clk, by its provider tuna::ext::tick.
  ::tuna::ext::tick t_impl;
  virtual bool t_count(uint64_t arg, uint64_t& ret) { return t_impl.count(arg, ret); }
  virtual void t_tick(clock_id c) { if (c == clock_id::clk) t_impl.on_tick(); }
  virtual void t_reset(reset_id) { t_impl.on_reset(); }
  virtual std::string t_show() { return t_impl.show(); }
};

// The state: a field per register, an array per memory and a flag per reset
// level.
struct state_t {
  uint64_t a = 0x0ull;  // reg a : bits 8 @clk = 0x00#8 reset rst_n
  uint64_t b = 0x0ull;  // reg b : bits 8 @clk = 0x00#8 reset srst_n
  bool arst = false;  // the level of reset rst_n
  bool srst = false;  // the level of reset srst_n
};

// A cycle's log, Kôika's: per register and memory, whether it was read
// through port 1 and what was written through each port; per extern, the
// action calls. Only for what some rule or method writes.
struct log_t {
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } a;
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } b;
};

// The model: the state, the cycle's logs, and a function per rule, per
// method of the design's interface and per clock.
struct model {
  explicit model(externs& e) : ext(e) {}
  state_t state;
  log_t log;  // what the rules that fired so far in the cycle did (Kôika's L)
  log_t acc;  // that, and what the current rule did so far (L ++ ℓ)
  externs& ext;
  const char* why = nullptr;  // why the last rule or method failed
  bool fail(const char* w) {
    why = w;
    return false;
  }

  // rule step @clk =
  //   a.wr0(a.rd0 + 0x01#8);
  //   b.wr0(b.rd0 + 0x02#8)
  bool rule_step() {
    {
      if (log.a.wr0 || log.a.wr1) return fail("a.rd0 after a write earlier in the cycle");
      if (acc.a.wr0 || acc.a.wr1 || acc.a.rd1) return fail("a.wr0 after a write or an rd1 in the cycle");
      acc.a.wr0 = true;
      acc.a.data0 = ((state.a + 0x1ull) & 0xffull);
      if (log.b.wr0 || log.b.wr1) { why = "b.rd0 after a write earlier in the cycle"; goto rollback; }
      if (acc.b.wr0 || acc.b.wr1 || acc.b.rd1) { why = "b.wr0 after a write or an rd1 in the cycle"; goto rollback; }
      acc.b.wr0 = true;
      acc.b.data0 = ((state.b + 0x2ull) & 0xffull);
    }
    log.a = acc.a;
    log.b = acc.b;
    return true;
  rollback:
    acc.a = log.a;
    acc.b = log.b;
    return false;
  }

  // method count(arg) =
  //   a.rd0
  bool value_count(uint64_t, uint64_t& ret) {
    if (log.a.wr0 || log.a.wr1) return fail("a.rd0 after a write earlier in the cycle");
    ret = state.a;
    return true;
  }

  // method slow(arg) =
  //   b.rd0
  bool value_slow(uint64_t, uint64_t& ret) {
    if (log.b.wr0 || log.b.wr1) return fail("b.rd0 after a write earlier in the cycle");
    ret = state.b;
    return true;
  }

  // method ticks(arg) =
  //   t.count
  bool value_ticks(uint64_t, uint64_t& ret) {
    uint64_t count = 0;
    if (!ext.t_count(0x0ull, count)) return fail("in t.count: abort");
    ret = count;
    return true;
  }

  // method inReset(arg) =
  //   arst.asserted
  bool value_inReset(uint64_t, uint64_t& ret) {
    ret = uint64_t(state.arst);
    return true;
  }

  // method inSync(arg) =
  //   srst.asserted
  bool value_inSync(uint64_t, uint64_t& ret) {
    ret = uint64_t(state.srst);
    return true;
  }

  // schedule clk = [value count; value slow; value ticks; value inReset;
  //     value inSync; step]
  void cycle_clk(const inputs& in, const resets& rs, report* rep) {
    // The levels of the resets of the clock.
    if (!rs.rst_n) state.arst = false;
    state.srst = rs.srst_n;
    log = log_t{};
    acc = log_t{};
    {
      uint64_t ret = 0;
      bool ok = value_count(in.count_arg, ret);
      if (rep) rep->values[0] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_slow(in.slow_arg, ret);
      if (rep) rep->values[1] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_ticks(in.ticks_arg, ret);
      if (rep) rep->values[2] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_inReset(in.inReset_arg, ret);
      if (rep) rep->values[3] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_inSync(in.inSync_arg, ret);
      if (rep) rep->values[4] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    if (rule_step()) { if (rep) rep->fired.push_back("step"); }
    else if (rep) rep->failed.emplace_back("step", why);
    // The commit.
    if (rs.rst_n) state.a = 0x0ull;
    else if (log.a.wr1) state.a = log.a.data1;
    else if (log.a.wr0) state.a = log.a.data0;
    if (rs.srst_n) state.b = 0x0ull;
    else if (log.b.wr1) state.b = log.b.data1;
    else if (log.b.wr0) state.b = log.b.data0;
    ext.t_tick(clock_id::clk);
    if (rs.rst_n) ext.t_reset(reset_id::rst_n);
    // The asynchronous resets asserted, from the edge on.
    if (rs.rst_n) state.arst = true;
  }

  // An asynchronous reset between ticks: its levels are raised, every
  // register with that reset takes its initial value, and every extern with
  // that reset among its reset ports is reset.
  void async_reset(reset_id r) {
    if (r == reset_id::rst_n) {
      state.a = 0x0ull;
      ext.t_reset(r);
      state.arst = true;
    }
  }

  // An event of a run (`stim_event`): a tick of a clock, with the inputs it
  // drives, the arguments of the outputs and the resets it asserts, or an
  // asynchronous reset.
  void event(const stim_event& e, report* rep) {
    if (e.async) {
      async_reset(static_cast<reset_id>(e.index));
      return;
    }
    inputs in;
    in.count_arg = (uint64_t)e.out_args[0];
    in.slow_arg = (uint64_t)e.out_args[1];
    in.ticks_arg = (uint64_t)e.out_args[2];
    in.inReset_arg = (uint64_t)e.out_args[3];
    in.inSync_arg = (uint64_t)e.out_args[4];
    resets rs;
    rs.rst_n = e.asserted[0];
    rs.srst_n = e.asserted[1];
    if (e.index == 0) cycle_clk(in, rs, rep);
  }

  // The state as the trace prints it: a line per register, memory and extern.
  void print_state() {
    std::printf("  %s = %s\n", "a", hex(state.a, 8).c_str());
    std::printf("  %s = %s\n", "b", hex(state.b, 8).c_str());
    std::printf("  %s = %s\n", "t", ext.t_show().c_str());
  }
};

// A tick's line of the trace.
inline void print_tick(unsigned long k, const char* clk, const std::string& args,
                       const report& r) {
  std::printf("tick %lu %s%s: fired", k, clk, args.c_str());
  for (const char* f : r.fired) std::printf(" %s", f);
  if (!r.failed.empty()) {
    std::printf("; failed");
    for (const auto& f : r.failed) std::printf(" %s (%s)", f.first, f.second);
  }
  if (r.values[0].called) {
    if (r.values[0].ok) std::printf("; %s = %s", "count", hex(r.values[0].ret, 8).c_str());
    else std::printf("; %s failed: %s", "count", r.values[0].why);
  }
  if (r.values[1].called) {
    if (r.values[1].ok) std::printf("; %s = %s", "slow", hex(r.values[1].ret, 8).c_str());
    else std::printf("; %s failed: %s", "slow", r.values[1].why);
  }
  if (r.values[2].called) {
    if (r.values[2].ok) std::printf("; %s = %s", "ticks", hex(r.values[2].ret, 32).c_str());
    else std::printf("; %s failed: %s", "ticks", r.values[2].why);
  }
  if (r.values[3].called) {
    if (r.values[3].ok) std::printf("; %s = %s", "inReset", hex(r.values[3].ret, 1).c_str());
    else std::printf("; %s failed: %s", "inReset", r.values[3].why);
  }
  if (r.values[4].called) {
    if (r.values[4].ok) std::printf("; %s = %s", "inSync", hex(r.values[4].ret, 1).c_str());
    else std::printf("; %s failed: %s", "inSync", r.values[4].why);
  }
  std::printf("\n");
}

// The design's clocks, inputs, outputs and resets, by name, as a stimulus
// refers to them.
inline design_desc describe() {
  design_desc d;
  d.clocks.push_back("clk");
  d.outputs.push_back({"count", 0u, "clk"});
  d.outputs.push_back({"slow", 0u, "clk"});
  d.outputs.push_back({"ticks", 0u, "clk"});
  d.outputs.push_back({"inReset", 0u, "clk"});
  d.outputs.push_back({"inSync", 0u, "clk"});
  d.resets.push_back({"rst_n", "clk", true});
  d.resets.push_back({"srst_n", "clk", false});
  return d;
}

// The program: the run its arguments say, `[cycles] [--stimulus file]`
// (`read_args`), printed as the plain trace of `tuna run --plain`: a tick's
// line numbered among the ticks of its clock, an asynchronous reset's
// `async <reset>`, each followed by the state.
inline int run(int argc, char** argv, externs& ext) {
  const design_desc d = describe();
  run_events events;
  if (int status = read_args(argc, argv, d, events)) return status;
  std::unique_ptr<model> m(new model(ext));
  std::printf("initial\n");
  m->print_state();
  std::vector<unsigned long> ticks(d.clocks.size(), 0);
  report rep;
  for (const stim_event& e : events) {
    rep.clear();
    m->event(e, &rep);
    if (e.async) std::printf("async %s\n", d.resets[e.index].name);
    else print_tick(++ticks[e.index], d.clocks[e.index], bracket(d, e), rep);
    m->print_state();
  }
  return 0;
}
"#

#guard (low?.map fun D => (Cpp.designPart D).toOption) == some (some model)
#guard ((Design.parse highText).toOption.map fun D => (Cpp.designPart D).toOption) == some (some model)

/-! ## The files -/

/-- Checks that `examples/lowReset.tuna` and `stimuli/lowReset.stim`, under
the two directories given, are `lowText` and `lowStim`, which the checks
above are about. -/
def main (args : List String) : IO UInt32 := do
  let [examples, stimuli] := args
    | IO.eprintln "usage: low-reset--bin <examples dir> <stimuli dir>"; return 2
  let mut failed := false
  for (path, want) in
      [(s!"{examples}/lowReset.tuna", lowText), (s!"{stimuli}/lowReset.stim", lowStim)] do
    if (← IO.FS.readFile path) != want then
      IO.eprintln s!"{path} is not the text Test/LowReset.lean checks; copy it there"
      failed := true
    else IO.println s!"{path}: the text Test/LowReset.lean checks"
  return if failed then 1 else 0
