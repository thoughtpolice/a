-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Cpp
public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the emitter while this module elaborates.
meta import Tuna.Backend.Cpp
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# The C++ simulator

The plain trace and the generated code, checked while this module
elaborates: names, values, a golden for `collatz`, a function per rule
for every example, and what is not supported. Then designs that exercise
what the examples do not, for the `sim-*` targets of `BUILD`, which
compile their simulators and compare their traces with `runPlain`'s:

- `ops`: every operator at widths from 0 to 128 bits, shifts by
  constants, by small and by wide amounts, comparisons as values,
  conditionals and `let`s, from registers that change in every cycle;
- `ports`: rules on two registers and a memory that read and write them
  through both ports, as bits of a counter say, so that the cycles meet
  every conflict, forwarding by address, α, and `abort`;
- `methods`: the top module's value methods in its schedule (one fails
  as a value method that writes), and a childless leaf's methods, one
  aborting, one called twice;
- `calls`: an extern with two value methods and two action methods, its
  ports' conflicts and its readiness, on two clocks, with a synchronous
  and an asynchronous reset that both a register and the extern sample
  (the extern has a method on each clock, so the resets of both reach
  it), and an output with an argument on the second clock
  (Test/CallsExterns.cpp implements the extern as `calls.oracle` does);
- `corners`: what the code generator could get wrong: names that C++ or
  the model takes, code after a certain failure, values of no bits, and
  an input and an output wider than 64 bits;
- `bigMem`: a memory of `2 ^ 12` entries with sparse initial contents,
  written through both ports at addresses nearly all beyond the 256
  entries the trace lists, so that the comparison rests on the digest of
  every entry (`Cpp.memDigest`), and read back through a register;
- `wideOps`: every operator at widths of 129, 192, 256, 300 and 512 bits,
  the C++ simulator's `wide` values;
- `wideState`: `wide` values in state, methods and externs: a register of
  512 bits, a memory of 512 entries of 256 bits written beyond the 256 the
  trace lists, an input of 200 bits, an output that takes 200 bits and
  returns 512, and an extern whose methods take 300 and 192 bits and
  return 256 (Test/WideExterns.cpp implements it as `wideState.oracle`
  does);
- `bramTest`: the library's `bram`, a RAM of `2 ^ 9` words of 8 bits and
  a ROM of `2 ^ 8` words of 32 bits booted from an image written in the
  design: writes then reads, a read and a write of one address in one
  cycle (the read gets the word the write replaces), a read of an address
  never written, an input that writes and an output that reads the RAM,
  and a reset, which reaches the registers and neither memory (its
  stimulus asserts it). Its simulator binds the library's provider, its
  SystemVerilog the library's `tuna_bram`, and its `synth-bramTest-ice40`
  target checks that Yosys maps both to iCE40 block RAMs.

`main` prints a design's model (`cpp <design>`), its plain trace (`run
<design> [<cycles>] [--stimulus <file>]`, as `tuna run --plain` does) or
the designs' names (`list`). The `sim-*-stim` targets run the stimuli of
`stimuli/` on `calls`, `methods`, `corners` and `wideState` with it.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

namespace Tuna.CppTest

/-! ## Names and values -/

#guard Cpp.sanitize "q.valid" == "q_valid"
#guard Cpp.sanitize "a..b" == "a_b" && Cpp.sanitize "_x" == "x_x" && Cpp.sanitize "0x" == "x0x"
#guard Cpp.sanitize "int" == "int_" && Cpp.sanitize "EOF" == "EOF_" && Cpp.sanitize "PC" == "PC"
#guard Cpp.sanitize "state_" == "state_" && Cpp.sanitize "" == "x"
#guard (Cpp.Names.initial.freshAll ["r", "r", "r_1", "log"]).1 == ["r", "r_1", "r_1_1", "log_"]
#guard Cpp.showValue (0#0) == "0x0#0" && Cpp.showValue (0x2a#8) == "0x2a#8" &&
  Cpp.showValue (1#65) == "0x00000000000000001#65"
#guard Cpp.litCode 8 0x2a == "0x2aull" && Cpp.litCode 100 5 == "((u128)0x5ull)"
#guard Cpp.litCode 128 (2 ^ 64 + 1) == "(((u128)0x1ull << 64) | 0x1ull)"
-- Above 128 bits, a `wide`: its words, the least significant first, those
-- of 0 at the top left out.
#guard Cpp.cty 64 == "uint64_t" && Cpp.cty 128 == "u128" && Cpp.cty 129 == "wide<129>" &&
  Cpp.sty 512 == "wide<512>" && Cpp.sty 100 == "u128"
#guard Cpp.litCode 129 0 == "wide<129>{}" &&
  Cpp.litCode 200 (2 ^ 65 + 1) == "wide<200>{0x1ull, 0x2ull}"
#guard Cpp.litCode 256 (2 ^ 255) == "wide<256>{0x0ull, 0x0ull, 0x0ull, 0x8000000000000000ull}"
#guard Cpp.cstr "a\"b\\c\n" == "\"a\\\"b\\\\c\\n\""

/-! ## The plain trace -/

-- One line per tick, the state after it below; both rules fire in every
-- cycle of `collatzEhr`.
#guard Driver.exec ["run", "--plain", "collatzEhr", "3"] ==
  { out := "initial\n  r = 0x07#8\n" ++
      "tick 1 clk: fired divide multiply\n  r = 0x16#8\n" ++
      "tick 2 clk: fired divide multiply\n  r = 0x22#8\n" ++
      "tick 3 clk: fired divide multiply\n  r = 0x34#8\n" }
-- Failures with why, outputs with what they returned, memories as their
-- entries and the digest of all of them: FNV-1a over the bytes `00 00 00
-- 00`, then over `11 00 00 00`.
#guard ((Driver.exec ["run", "--plain", "io", "1"]).out.splitOn "\n").take 4 ==
  ["initial", "  v = 0x00#8", "tick 1 clk: fired bump; get = 0x00#8", "  v = 0x01#8"]
#guard ((Driver.exec ["run", "--plain", "memConflict", "1"]).out.splitOn "\n").take 4 ==
  ["initial", "  rf = [0x00#8, 0x00#8, 0x00#8, 0x00#8] #fnv64 0x4d25767f9dce13f5",
   "tick 1 clk: fired first; failed second (rf.wr0 after a write or an rd1 in the cycle)",
   "  rf = [0x11#8, 0x00#8, 0x00#8, 0x00#8] #fnv64 0xacd58afcaaf42074"]

/-! ## The digest of a memory

FNV-1a of 64 bits (`Cpp.memDigest`) over each entry's bytes, the least
significant first: the standard test vectors are memories of one entry,
`"a"` a byte and `"foobar"` 48 bits read from the low byte up, and a
memory of 0-bit entries has no bytes. -/

#guard Cpp.memDigest (fun (_ : BitVec 0) => 0x61#8) == 0xaf63dc4c8601ec8c
#guard Cpp.memDigest (fun (_ : BitVec 0) => 0x7261626f6f66#48) == 0x85944171f73967e8
#guard Cpp.memDigest (fun (_ : BitVec 3) => 0#0) == 0xcbf29ce484222325
#guard Cpp.showMem (fun (a : BitVec 1) => if a = 1 then 3#8 else 0) ==
  "[0x00#8, 0x03#8] #fnv64 0x08328507b4eb6ad4"
#guard Cpp.showDigest 0xcbf29ce484222325 == "0xcbf29ce484222325" &&
  Cpp.showDigest 1 == "0x0000000000000001"
-- A design and its flattening print the same state, by the same paths,
-- and differ only in why some rules fail: in the flattening, a failure in
-- an inlined method is not wrapped in `inMethod`. `run` takes the design
-- flattened unless `--no-opt` says otherwise.
#guard ((Driver.exec ["run", "--plain", "--no-opt", "fifoPipe", "4"]).out.splitOn "\n").filter
    (!·.startsWith "tick") ==
  ((Driver.exec ["run", "--plain", "--no-opt", "--flatten", "fifoPipe", "4"]).out.splitOn "\n").filter
    (!·.startsWith "tick")
#guard ((Driver.exec ["run", "--plain", "--no-opt", "fifoPipe", "1"]).out.splitOn "\n").contains
  "tick 1 clk: fired produce; failed consume (in q.first: abort)"
#guard ((Driver.exec ["run", "--plain", "--no-opt", "--flatten", "fifoPipe", "1"]).out.splitOn
    "\n").contains "tick 1 clk: fired produce; failed consume (abort)"
#guard Driver.exec ["run", "--plain", "fifoPipe", "4"] ==
  Driver.exec ["run", "--plain", "--no-opt", "--flatten", "fifoPipe", "4"]
-- `--plain` is an option of `run` only.
#guard (Driver.exec ["print", "--plain", "collatz"]).err.startsWith
  "tuna: --plain is an option of run only\n"

/-! ## The generated code -/

/-- The error of `e`, if it is one. -/
def errorOf : Except String String → Option String
  | .error e => some e
  | .ok _ => none

/-- The lines of the C++ program of `D`, or none. -/
def cppLines (D : Design) : List String :=
  match D.toCpp with
  | .ok s => s.splitOn "\n"
  | .error _ => []

-- Every example compiles once flattened, with a function per rule, and a
-- cycle function per clock.
#guard all.all fun e =>
  let ls := cppLines e.design.flatten
  !ls.isEmpty &&
    e.design.flatten.rules.all (fun (_, r, _) =>
      ls.any (·.startsWith s!"  bool rule_{Cpp.sanitize r}()")) &&
    e.design.clocks.all fun c => ls.any (·.startsWith s!"  void cycle_{Cpp.sanitize c}(")

-- The designs with sub-modules compile only flattened, which `cpp` does
-- unless `--no-opt` says otherwise.
#guard (fifoPipe.design.toCpp).toOption.isNone && (fifoPipe.design.flatten.toCpp).toOption.isSome
#guard (Driver.exec ["cpp", "--no-opt", "fifoPipe"]).err ==
  "tuna: fifoPipe cannot be compiled to C++: its top module has a sub-module, and only flat " ++
    "modules compile (`--flatten` flattens it)\n"
#guard (Driver.exec ["cpp", "--no-opt", "fifoPipe"]).code == 2
#guard Driver.exec ["cpp", "--no-opt", "--flatten", "fifoPipe"] ==
  { out := (fifoPipe.design.flatten.toCpp).toOption.get! }
#guard Driver.exec ["cpp", "fifoPipe"] ==
  { out := (fifoPipe.design.flatten.optimize.toCpp).toOption.get! }

-- The model of `collatz` (Kôika §2.1): `divide` and `multiply` read and
-- write `r` through port 0, so `multiply`'s read fails once `divide` has
-- written `r`. A failure before the rule changed `acc` just returns.
#guard (Cpp.designPart collatz.design).toOption == some r#"
// The design's clocks and resets.
enum class clock_id { clk };
enum class reset_id {};

// The resets asserted in a tick.
struct resets {
};

// The environment's side of a tick: the argument of every output (value
// method) read, and whether every input (action method) is driven, and
// with what.
struct inputs {
};

// What a tick did: the rules that fired, those that failed and why, and
// what each output and input of the design returned.
struct report {
  std::vector<const char*> fired;
  std::vector<std::pair<const char*, const char*>> failed;
  std::array<value_out, 0> values{};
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
};

// The state: a field per register, an array per memory and a flag per reset
// level.
struct state_t {
  uint64_t r = 0x7ull;  // reg r : bits 8 @clk = 0x07#8
};

// A cycle's log, Kôika's: per register and memory, whether it was read
// through port 1 and what was written through each port; per extern, the
// action calls. Only for what some rule or method writes.
struct log_t {
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } r;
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

  // rule divide @clk =
  //   let v = r.rd0 in
  //   if slice[0,1](v) == 0x0#1 then r.wr0(v >> 0x01#8)
  bool rule_divide() {
    if (log.r.wr0 || log.r.wr1) return fail("r.rd0 after a write earlier in the cycle");
    const uint64_t v = state.r;
    if ((v & 0x1ull) == 0x0ull) {
      if (acc.r.wr0 || acc.r.wr1 || acc.r.rd1) return fail("r.wr0 after a write or an rd1 in the cycle");
      acc.r.wr0 = true;
      acc.r.data0 = (v >> 1);
    }
    log.r = acc.r;
    return true;
  }

  // rule multiply @clk =
  //   let v = r.rd0 in
  //   if slice[0,1](v) == 0x1#1 then r.wr0(0x03#8 * v + 0x01#8)
  bool rule_multiply() {
    if (log.r.wr0 || log.r.wr1) return fail("r.rd0 after a write earlier in the cycle");
    const uint64_t v = state.r;
    if ((v & 0x1ull) == 0x1ull) {
      if (acc.r.wr0 || acc.r.wr1 || acc.r.rd1) return fail("r.wr0 after a write or an rd1 in the cycle");
      acc.r.wr0 = true;
      acc.r.data0 = ((((0x3ull * v) & 0xffull) + 0x1ull) & 0xffull);
    }
    log.r = acc.r;
    return true;
  }

  // schedule clk = [divide; multiply]
  void cycle_clk(const inputs&, const resets&, report* rep) {
    log = log_t{};
    acc = log_t{};
    if (rule_divide()) { if (rep) rep->fired.push_back("divide"); }
    else if (rep) rep->failed.emplace_back("divide", why);
    if (rule_multiply()) { if (rep) rep->fired.push_back("multiply"); }
    else if (rep) rep->failed.emplace_back("multiply", why);
    // The commit.
    if (log.r.wr1) state.r = log.r.data1;
    else if (log.r.wr0) state.r = log.r.data0;
  }

  // An event of a run (`stim_event`): a tick of a clock, with the inputs it
  // drives, the arguments of the outputs and the resets it asserts, or an
  // asynchronous reset.
  void event(const stim_event& e, report* rep) {
    if (e.async) {
      return;
    }
    inputs in;
    resets rs;
    if (e.index == 0) cycle_clk(in, rs, rep);
  }

  // The state as the trace prints it: a line per register, memory and extern.
  void print_state() {
    std::printf("  %s = %s\n", "r", hex(state.r, 8).c_str());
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
  std::printf("\n");
}

// The design's clocks, inputs, outputs and resets, by name, as a stimulus
// refers to them.
inline design_desc describe() {
  design_desc d;
  d.clocks.push_back("clk");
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

-- `collatzEhr`'s `multiply` reads through port 1, marking `acc`, so its
-- failure after that rolls back.
#guard (cppLines collatzEhr.design).contains
  "        if (acc.r.wr1) { why = \"r.wr1 after another wr1 in the cycle\"; goto rollback; }"
-- A memory that nothing writes has no log and its reads check nothing:
-- `memSum` reads `rf`. Names that C++ or the model takes get an `_`.
#guard (cppLines memSum.design).contains
  "      acc.acc_.data0 = ((state.acc_ + ((uint64_t)state.rf[state.idx])) & 0xffull);"
-- Resets: synchronous at the commit of their clock, asynchronous also
-- between ticks.
#guard
  let ls := cppLines twoClocks.design
  ls.contains "    if (rs.rstA) state.a = 0x0ull;" && ls.contains "  void async_reset(reset_id r) {"
-- Resets read as values (`resetLevels`, flattened): a flag per level, the
-- top's and the former sub-module's, set by `cycle_clk` before its schedule
-- (a synchronous reset's from the tick, an asynchronous one's lowered unless
-- the tick asserts it) and raised after the commit for an asserted
-- asynchronous one, and by `async_reset`; a read is the flag; the trace
-- prints no level, as the RTL keeps none.
#guard
  let ls := cppLines resetLevels.design.flatten
  ["  bool q_rst = false;  // the level of reset rst", "  bool rst = false;  // the level of reset rst",
    "  bool arst = false;  // the level of reset arst", "    state.q_rst = rs.rst;",
    "    state.rst = rs.rst;", "    if (!rs.arst) state.arst = false;",
    "    if (rs.arst) state.arst = true;", "      state.arst = true;",
    "      acc.inReset.data0 = uint64_t(state.rst);"].all ls.contains &&
    !ls.any (·.contains "\"q.rst\", ")
-- A flattening's token compiles to nothing but its α: `fjfjViolation`'s
-- rule calls `q.tok` twice in a row, so it fails there, and needs no flag.
#guard
  let ls := cppLines fjfjViolation.design.flatten
  ls.contains "      why = \"a second action call on q.tok\";" &&
    !ls.any (·.contains "alpha_q_tok")
/-! ## Values of any width

A value of more than 128 bits is a `wide` (`Cpp.cty`), with no limit on
its width; what is not supported is a memory larger than every backend
supports. -/

/-- A register of `w` bits from `init`, and a rule writing it what it reads.
The bounds are proved by hand, as for `memOf` below. -/
def copyReg (w : Nat) (init : BitVec w) : Design where
  name := "wide"
  iface := .onClocks ["clk"]
  top := .node' (S := [("r", (Reg.mk' (.bits w) init).iface)])
    (.noMethods
      [{ name := "copy", clock := "clk",
         body := .wr .p0 0 (.rd .p0 0 (by exact Nat.zero_lt_one) (by exact Nat.zero_lt_two))
           (by exact Nat.zero_lt_one) (by exact Nat.zero_lt_two) }]
      (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
    (.cons "r" (.reg (.mk' (.bits w) init)) .nil)

-- 128 bits, a `u128`, and 129, a `wide<129>`.
#guard (copyReg 128 0).toCpp.toOption.isSome
#guard
  let ls := cppLines (copyReg 129 (1 <<< 128))
  ls.contains
      ("  wide<129> r = wide<129>{0x0ull, 0x0ull, 0x1ull};  // reg r : bits 129 @clk = " ++
        "0x100000000000000000000000000000000#129") &&
    ls.contains "  struct { bool rd1, wr0, wr1; wide<129> data0, data1; } r;" &&
    ls.contains "    std::printf(\"  %s = %s\\n\", \"r\", hex(state.r, 129).c_str());"

/-- A value of 160 bits in a rule, cut to 32 bits. -/
def wideValue : Design where
  name := "wideValue"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods
      [{ name := "cut", clock := "clk",
         body := .wr .p0 0 (.unop (.slice 0 32) (.unop (.repeat 5) (.rd .p0 0))) }]
      (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "r" (.reg (.mk' (.bits 32) 0)) .nil)

#guard (cppLines wideValue).contains
  "    acc.r.data0 = (((uint64_t)tuna::rep<wide<160>>(((wide<160>)state.r), 32, 5)) & 0xffffffffull);"

/-- A memory of `2 ^ addr` bytes, all 0, and a rule writing it. The
bounds are proved by hand, since `decide` cannot see through a variable
`addr`. -/
def memOf (addr : Nat) : Design where
  name := "memOf"
  iface := .onClocks ["clk"]
  top := .node' (S := [("big", (Mem.mk' addr 8 0).iface)])
    (.noMethods [⟨"poke", "clk", .act 0 0 (.const 1) Nat.zero_lt_one (by simp [Mem.iface])⟩]
      (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
    (.cons "big" (.mem (.mk' addr 8 0)) .nil)

-- Up to `2 ^ 20` entries (`Mem.maxAddr`), and not one address bit more:
-- the SystemVerilog emitter refuses the same memories with the same
-- message (`Mem.unsupported?`), and so do the printer and `tuna check`
-- (Test/Driver.lean).
#guard (memOf 20).toCpp.toOption.isSome
#guard errorOf (memOf 21).toCpp == some "memory big has 2 ^ 21 entries (up to 2 ^ 20 are supported)"
#guard errorOf (memOf 21).toVerilog == errorOf (memOf 21).toCpp
#guard errorOf (memOf 64).toVerilog ==
  some "memory big has 2 ^ 64 entries (up to 2 ^ 20 are supported)"

/-! ## `ops`: every operator -/

namespace ops

/-- A register of `w` bits, holding `v` at first. -/
def reg (w : Nat) (v : Nat := 0) : Reg := .mk' (.bits w) (BitVec.ofNat w v)

/-- Four registers that change in every cycle (`a`, `b`, `c`, `d`), then
one per result. -/
def regs : List (String × Reg) :=
  [("a", reg 64 0x0123456789abcdef), ("b", reg 64 0xfedcba9876543210),
   ("c", reg 128 0x0f1e2d3c4b5a69788796a5b4c3d2e1f0), ("d", reg 13 0x1234),
   ("rnot", reg 7), ("rzext", reg 100), ("rsext", reg 100), ("rsext64", reg 64),
   ("rsext128", reg 128), ("rtrunc", reg 5), ("rslice", reg 30), ("rrep", reg 36),
   ("rrep2", reg 128), ("rlogic", reg 64), ("rarith", reg 64), ("rarith128", reg 128),
   ("rarith13", reg 13), ("rshl", reg 64), ("rlshr", reg 64), ("rashr", reg 64),
   ("rshift128", reg 128), ("rshiftwide", reg 64), ("rconst", reg 64), ("rcat", reg 72),
   ("rcat2", reg 20), ("rcmp", reg 10), ("rsel", reg 4), ("rzero", reg 0), ("rite", reg 64),
   ("rlet", reg 16), ("rbool", reg 1), ("rmisc", reg 24)]

/-- The registers' scope. -/
def scope : Scope := regs.map fun (n, r) => (n, r.iface)

/-- `a.rd0`. -/
def a {Γ : Ctx} : Action scope Γ (.bits 64) := .rd .p0 0
/-- `b.rd0`. -/
def b {Γ : Ctx} : Action scope Γ (.bits 64) := .rd .p0 1
/-- `c.rd0`. -/
def c {Γ : Ctx} : Action scope Γ (.bits 128) := .rd .p0 2
/-- `d.rd0`. -/
def d {Γ : Ctx} : Action scope Γ (.bits 13) := .rd .p0 3

/-- `slice[lo,len](x)`. -/
def sl {Γ : Ctx} {n : Nat} (lo len : Nat) (x : Action scope Γ (.bits n)) :
    Action scope Γ (.bits len) :=
  .unop (.slice lo len) x

/-- The rule named after the register at `i`, which `body` writes. -/
def res (i : Nat) (body : Action scope [] .unit) (h : i < scope.length := by decide) :
    Rule scope where
  name := (scope[i]'h).1
  clock := "clk"
  body := body

/-- The registers as children of a node over their scope. -/
def regChildren : (l : List (String × Reg)) → Children (l.map fun (n, r) => (n, r.iface))
  | [] => .nil
  | (n, r) :: rest => .cons n (.reg r) (regChildren rest)

/-- Ten comparisons, as ten bits. -/
def cmps : Action scope [] (.bits 10) :=
  .binop .concat (.binop .eq d (sl 13 13 a)) <| .binop .concat (.binop .ult d (sl 13 13 a)) <|
  .binop .concat (.binop .ule d (sl 13 13 a)) <| .binop .concat (.binop .slt d (sl 13 13 a)) <|
  .binop .concat (.binop .sle d (sl 13 13 a)) <|
  .binop .concat (.binop .ult c (.binop .mul c (.const 3))) <|
  .binop .concat (.binop .slt c (.binop .add c (.const 5))) <|
  .binop .concat (.binop .sle (sl 0 64 c) a) <|
  .binop .concat (.binop .eq (sl 0 1 a) (sl 1 1 a)) (.binop .slt (sl 0 1 a) (sl 1 1 a))

/-- A rule per result, then `step`, which moves `a`, `b`, `c` and `d` on. -/
def rules : List (Rule scope) :=
  [res 4 <| .wr .p0 4 (.unop .not (sl 3 7 a)),
   res 5 <| .wr .p0 5 (.unop (.zext 100) (sl 5 33 a)),
   res 6 <| .wr .p0 6 (.unop (.sext 100) d),
   res 7 <| .wr .p0 7 (.unop (.sext 64) (sl 7 20 b)),
   res 8 <| .wr .p0 8 (.unop (.sext 128) (sl 1 65 c)),
   res 9 <| .wr .p0 9 (.unop (.sext 5) d),
   res 10 <| .wr .p0 10 (sl 100 30 c),
   res 11 <| .wr .p0 11 (.unop (.repeat 4) (sl 0 9 a)),
   res 12 <| .wr .p0 12 (.unop (.repeat 2) a),
   res 13 <| .wr .p0 13 (.binop .xor (.binop .and a b) (.binop .or a (.unop .not b))),
   res 14 <| .wr .p0 14 (.binop .sub (.binop .add a b) (.binop .mul a b)),
   res 15 <| .wr .p0 15 (.binop .add (.binop .mul c c) (.binop .sub c (.unop (.zext 128) a))),
   res 16 <| .wr .p0 16 (.binop .sub (.binop .mul d d) (.binop .add d (.const 1))),
   res 17 <| .wr .p0 17 (.binop .shl a (sl 0 7 b)),
   res 18 <| .wr .p0 18 (.binop .lshr a (sl 0 7 b)),
   res 19 <| .wr .p0 19 (.binop .ashr a (sl 0 7 b)),
   res 20 <| .wr .p0 20 (.binop .xor
     (.binop .xor (.binop .shl c (sl 0 8 b)) (.binop .ashr c (sl 8 8 b)))
     (.binop .lshr c (sl 0 8 a))),
   res 21 <| .wr .p0 21 (.binop .xor (.binop .shl a (.unop (.zext 70) (sl 0 7 b)))
     (.binop .ashr a (.unop (.zext 100) (sl 0 7 a)))),
   res 22 <| .wr .p0 22 (.binop .xor
     (.binop .xor (.binop .shl a (.const 3#8)) (.binop .lshr a (.const 65#8)))
     (.binop .xor (.binop .ashr a (.const 70#8)) (.binop .ashr a (.const 63#6)))),
   res 23 <| .wr .p0 23 (.binop .concat (sl 0 8 a) a),
   res 24 <| .wr .p0 24 (.binop .concat (sl 0 7 a) d),
   res 25 (.wr .p0 25 cmps),
   res 26 <| .wr .p0 26 (.binop .concat (.binop .sel a (sl 0 7 b)) <|
     .binop .concat (.binop .sel c (sl 0 8 b)) <|
     .binop .concat (.binop .sel d (sl 0 4 a)) (.binop .sel a (.const 70#8))),
   res 27 <| .wr .p0 27 (.unop (.zext 0) a),
   res 28 <| .wr .p0 28 (.ite (.binop .sel a (.const 0#1)) (.binop .xor a b)
     (.ite (.binop .ule d (sl 0 13 b)) b (.binop .add a (.const 1)))),
   res 29 <| .wr .p0 29 (.let_ "x" (sl 0 16 a) (.let_ "y" (sl 16 16 a)
     (.ite (.binop .ult (.var (.there .here)) (.var .here))
       (.binop .sub (.var (.there .here)) (.var .here))
       (.binop .sub (.var .here) (.var (.there .here)))))),
   res 30 <| .wr .p0 30 (.binop .xor
     (.let_ "p" (.binop .eq a b) (.let_ "q" (.binop .ult d (sl 3 13 b))
       (.binop .xor (.var (.there .here)) (.var .here))))
     (.binop .xor (.unop .not (.binop .eq (sl 0 4 a) (sl 4 4 a))) (.binop .ult d (sl 0 13 a)))),
   res 31 <| .wr .p0 31 (.binop .concat (.unop (.sext 8) (sl 0 0 a)) <|
     .binop .concat (sl 60 10 a) (.unop (.repeat 3) (sl 0 2 b))),
   { name := "step", clock := "clk",
     body :=
       .seq (.wr .p0 0
           (.binop .add (.binop .mul a (.const 0x9e3779b97f4a7c15)) (.const 0x7f4a7c15)))
         (.seq (.wr .p0 1 (.binop .add (.binop .mul b (.const 6364136223846793005))
             (.const 1442695040888963407)))
           (.seq (.wr .p0 2 (.binop .add (.binop .mul c (.const 0x2360ed051fc65da44385df649fccf645))
               (.unop (.zext 128) b)))
             (.wr .p0 3 (.binop .add (.binop .mul d (.const 37)) (.const 11))))) }]

/-- Every rule once, `step` last. -/
def design : Design where
  name := "ops"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange _).map .rule)))
    (regChildren regs)

end ops

/-! ## `wideOps`: every operator on `wide` values

`ops` again, above 128 bits: every operator at widths of 129 (two words,
one bit of the second), 192, 256, 300 and 512 bits, on two operands that
change in every cycle, so that over the cycles their sign bits and carries
come out every way. Shifts by amounts that are mostly beyond the width
(10 bits of a counter, up to 1023), by amounts of 100 and of 200 bits, and
by constants at the words' boundaries; sign extensions, slices and
concatenations across the boundaries of the words, and a slice beyond the
width; products that overflow; signed comparisons of values that differ in
the top bit only; bit tests beyond the width; conversions from and to a
`uint64_t` and a `u128`; and a `let` and an `if` on `wide` values. A
result register per kind of operator and width holds the results side by
side (`catN`), each extended to one width where they differ. -/

namespace wideOps

/-- A register of `w` bits, holding `v` (modulo `2 ^ w`) at first. -/
def reg (w : Nat) (v : Nat := 0) : Reg := .mk' (.bits w) (BitVec.ofNat w v)

/-- How many results `logic` holds side by side. -/
def nLogic : Nat := 4
/-- How many results `arith` holds. -/
def nArith : Nat := 5
/-- How many results `shifts` holds. -/
def nShifts : Nat := 13
/-- How many results `ext` holds. -/
def nExt : Nat := 10
/-- How many results `slices` holds. -/
def nSlices : Nat := 8
/-- How many results `cats` holds. -/
def nCats : Nat := 6
/-- How many results `reps` holds. -/
def nReps : Nat := 5
/-- How many bits `cmp` holds. -/
def nCmp : Nat := 26
/-- How many results `misc` holds. -/
def nMisc : Nat := 3
/-- How many results `narrow` holds. -/
def nNarrow : Nat := 12
/-- The width each of `ext`'s results is extended to. -/
def extW (w : Nat) : Nat := 2 * w + 80
/-- The width each of `slices`'s results is extended to. -/
def sliceW (w : Nat) : Nat := w + 128

/-- The registers of width `w`: the operands `x` and `y`, then the results
of each kind. -/
def regsAt (w : Nat) : List (String × Reg) :=
  [(s!"x{w}", reg w (7 ^ w)), (s!"y{w}", reg w (11 ^ w)),
   (s!"logic{w}", reg (w * nLogic)), (s!"arith{w}", reg (w * nArith)),
   (s!"shifts{w}", reg (w * nShifts)), (s!"ext{w}", reg (extW w * nExt)),
   (s!"slices{w}", reg (sliceW w * nSlices)), (s!"cats{w}", reg (2 * w * nCats)),
   (s!"reps{w}", reg (3 * w * nReps)), (s!"cmp{w}", reg (1 * nCmp)),
   (s!"misc{w}", reg (w * nMisc))]

/-- The amounts `k` (16 bits) and `z` (200 bits), which change in every
cycle, what narrower values shifted by `wide` amounts give (`narrow`),
then the registers of each width. -/
def regs : List (String × Reg) :=
  [("k", reg 16 0x1d2c), ("z", reg 200 (13 ^ 50)), ("narrow", reg (128 * nNarrow))] ++
    [129, 192, 256, 300, 512].flatMap regsAt

/-- The registers' scope. -/
def scope : Scope := regs.map fun (n, r) => (n, r.iface)

/-- `slice[lo,len](x)`. -/
def sl {Γ : Ctx} {n : Nat} (lo len : Nat) (x : Action scope Γ (.bits n)) :
    Action scope Γ (.bits len) :=
  .unop (.slice lo len) x

/-- `a` zero-extended (or cut) to `w` bits, so that results of several
widths sit side by side. -/
def zx {Γ : Ctx} {n : Nat} (w : Nat) (a : Action scope Γ (.bits n)) : Action scope Γ (.bits w) :=
  .unop (.zext w) a

/-- The results `es` side by side, the first in the low bits. -/
def catN {Γ : Ctx} {w : Nat} :
    (es : List (Action scope Γ (.bits w))) → Action scope Γ (.bits (w * es.length))
  | [] => .const 0
  | e :: es => .binop .concat (catN es) e

/-- `k.rd0`, the counter. -/
def k {Γ : Ctx} : Action scope Γ (.bits 16) := .rd .p0 0
/-- `z.rd0`, 200 bits that are mostly a huge amount. -/
def z {Γ : Ctx} : Action scope Γ (.bits 200) := .rd .p0 1
/-- An amount of 10 bits, from 0 to 1023: beyond most of the widths. -/
def kk {Γ : Ctx} : Action scope Γ (.bits 10) := sl 0 10 k
/-- An amount of 200 bits below 512, which `tuna::amount` passes on. -/
def z1 {Γ : Ctx} : Action scope Γ (.bits 200) := .unop (.zext 200) (sl 0 9 k)
/-- An amount of 200 bits below 64. -/
def z0 {Γ : Ctx} : Action scope Γ (.bits 200) := .unop (.zext 200) (sl 0 6 k)
/-- An amount of 200 bits of at least `2 ^ 64` whose low word is below 64,
which only the high words put beyond every width. -/
def zh {Γ : Ctx} : Action scope Γ (.bits 200) :=
  .binop .concat (.binop .or (sl 64 136 z) (.const 1)) (.unop (.zext 64) (sl 0 6 k))
/-- An amount of 100 bits, a `u128`, from 0 to 1023. -/
def k100 {Γ : Ctx} : Action scope Γ (.bits 100) := .unop (.zext 100) kk

section
variable {Γ : Ctx} (w : Nat) (x y : Action scope Γ (.bits w))

/-- The constant of `w` bits with only the top bit set. -/
def top : Action scope Γ (.bits w) := .const (BitVec.ofNat w (2 ^ (w - 1)))

/-- `not`, `and`, `or`, `xor`. -/
def logic : Action scope Γ (.bits (w * nLogic)) :=
  catN [.unop .not x, .binop .and x y, .binop .or x y, .binop .xor x y]

/-- Sums, differences and products, with carries and borrows across the
words and products that overflow. -/
def arith : Action scope Γ (.bits (w * nArith)) :=
  catN [.binop .add x y, .binop .sub x y, .binop .sub y x, .binop .mul x y,
    .binop .add (.binop .mul x x) y]

/-- Shifts by amounts of 10, 100 and 200 bits, mostly beyond the width,
and by constants at the boundaries of the words. -/
def shifts : Action scope Γ (.bits (w * nShifts)) :=
  catN [.binop .shl x kk, .binop .lshr x kk, .binop .ashr x kk, .binop .shl x z1,
    .binop .lshr x z1, .binop .ashr x z1, .binop .ashr x z, .binop .shl x (.const 63#7),
    .binop .lshr x (.const 64#7), .binop .ashr x (.const 65#7), .binop .shl x k100,
    .binop .lshr y z, .binop .ashr y zh]

/-- Zero and sign extensions to wider `wide` values across the words'
boundaries, from a `uint64_t` and a `u128`, and cuts to narrower values of
every type. -/
def ext : Action scope Γ (.bits (extW w * nExt)) :=
  let e := extW w
  catN (w := e) [zx e (.unop (.zext (w + 70)) x), zx e (.unop (.sext (w + 77)) x),
    zx e (.unop (.sext w) (sl 3 (w - 63) x)), zx e (.unop (.sext w) (sl 0 64 y)),
    zx e (.unop (.sext (w + 64)) (sl 0 (w - 1) y)), zx e (.unop (.zext 100) x),
    zx e (.unop (.zext 64) x), zx e (.unop (.zext (w - 1)) x), zx e (.unop (.sext 100) x),
    zx e (.unop (.sext (w - 5)) y)]

/-- Slices across the words' boundaries, into every type, and beyond the
width. -/
def slices : Action scope Γ (.bits (sliceW w * nSlices)) :=
  let e := sliceW w
  catN (w := e) [zx e (sl 60 70 x), zx e (sl 100 (w - 50) x), zx e (sl (w - 10) 40 x),
    zx e (sl 1 w x), zx e (sl 64 64 x), zx e (sl 127 130 y), zx e (sl 0 (w + 64) x),
    zx e (sl 191 1 y)]

/-- Concatenations of `wide` values, of narrower ones into a `wide`, and of
constants. -/
def cats : Action scope Γ (.bits (2 * w * nCats)) :=
  let e := 2 * w
  catN (w := e) [zx e (.binop .concat x y), zx e (.binop .concat (sl 0 71 x) y),
    zx e (.binop .concat y (sl 0 7 x)), zx e (.binop .concat (sl 0 64 x) (sl 0 65 y)),
    zx e (.binop .concat x (.const 5#3)),
    zx e (.binop .concat (.const 0x123456789abcdef0fedcba98#96) (sl 0 33 y))]

/-- Repetitions of `wide` values and of narrower ones into a `wide`. -/
def reps : Action scope Γ (.bits (3 * w * nReps)) :=
  let e := 3 * w
  catN (w := e) [zx e (.unop (.repeat 3) x), zx e (.unop (.repeat 2) (sl 0 100 x)),
    zx e (.unop (.repeat 5) (sl 0 61 y)), zx e (.unop (.repeat w) (sl 5 1 x)),
    zx e (.unop (.repeat 3) (sl 0 43 y))]

/-- Every comparison, also of values that differ in the top bit only, and
bit tests within and beyond the width. -/
def cmp : Action scope Γ (.bits (1 * nCmp)) :=
  let xt : Action scope Γ (.bits w) := .binop .xor x (top w)
  catN [.binop .eq x y, .binop .eq x x, .binop .eq x xt, .binop .ult x y, .binop .ult y x,
    .binop .ule x y, .binop .ule x x, .binop .slt x y, .binop .slt y x, .binop .sle x y,
    .binop .slt x xt, .binop .slt xt x, .binop .sle x xt, .binop .sle xt x, .binop .sle x x,
    .binop .slt x x, .binop .sel x kk, .binop .sel x z1, .binop .sel x z,
    .binop .sel x (.const 63#7), .binop .sel x (.const 64#7),
    .binop .sel x (.const (BitVec.ofNat 10 (w - 1))), .binop .sel x (.const 128#8),
    .binop .sel x k100, .binop .sel y (.const (BitVec.ofNat 10 w)), .binop .sel x zh]

/-- `let`s and `if`s on `wide` values. -/
def misc : Action scope Γ (.bits (w * nMisc)) :=
  catN [.let_ "u" (.binop .mul x y)
      (.let_ "v" (.binop .add (.var .here) (.binop .lshr (.var .here) (.const 3#2)))
        (.ite (.binop .ult (.var (.there .here)) (.var .here))
          (.binop .xor (.var (.there .here)) (.unop .not (.var .here)))
          (.binop .sub (.var .here) (.var (.there .here))))),
    .ite (.binop .sel x (.const 3#2)) x y,
    .ite (.binop .slt x y) (.const (BitVec.ofNat w (5 ^ w))) (.binop .shl y (.const 1#1))]

/-- The next `x`. -/
def nextX : Action scope Γ (.bits w) :=
  .binop .add (.binop .mul x (.const (BitVec.ofNat w (3 ^ w)))) (.binop .lshr y (.const 7#4))
/-- The next `y`. -/
def nextY : Action scope Γ (.bits w) :=
  .binop .add (.binop .mul (.binop .xor y (.binop .shl x (.const 13#4)))
    (.const (BitVec.ofNat w (5 ^ w)))) (.const 1)

end

/-- A narrower value shifted by `wide` amounts: 64 and 100 bits, a
`uint64_t` and a `u128`, by an amount of 200 bits below 64, below 512,
mostly huge, and huge but small in its low word. -/
def narrow {Γ : Ctx} : Action scope Γ (.bits (128 * nNarrow)) :=
  let a : Action scope Γ (.bits 64) := sl 0 64 z
  let b : Action scope Γ (.bits 100) := sl 50 100 z
  catN (w := 128) [zx 128 (.binop .shl a z0), zx 128 (.binop .lshr a z0),
    zx 128 (.binop .ashr a z0), zx 128 (.binop .shl a z), zx 128 (.binop .ashr a z),
    zx 128 (.binop .shl b z1), zx 128 (.binop .ashr b z1), zx 128 (.binop .lshr b z),
    zx 128 (.binop .concat (.binop .sel a z0) (.binop .sel b z1)),
    zx 128 (.binop .concat (.binop .sel a z) (.binop .sel b z0)),
    zx 128 (.binop .shl a zh), zx 128 (.binop .concat (.binop .sel a zh) (.binop .lshr b zh))]

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- The rules of width `w`, given its operands and the writes of its
registers: one per result register, then `step`, which moves `x` and `y`
on. -/
def rulesAt (w : Nat) (x y : Action scope [] (.bits w))
    (wx wy : Action scope [] (.bits w) → Action scope [] .unit)
    (wLogic : Action scope [] (.bits (w * nLogic)) → Action scope [] .unit)
    (wArith : Action scope [] (.bits (w * nArith)) → Action scope [] .unit)
    (wShifts : Action scope [] (.bits (w * nShifts)) → Action scope [] .unit)
    (wExt : Action scope [] (.bits (extW w * nExt)) → Action scope [] .unit)
    (wSlices : Action scope [] (.bits (sliceW w * nSlices)) → Action scope [] .unit)
    (wCats : Action scope [] (.bits (2 * w * nCats)) → Action scope [] .unit)
    (wReps : Action scope [] (.bits (3 * w * nReps)) → Action scope [] .unit)
    (wCmp : Action scope [] (.bits (1 * nCmp)) → Action scope [] .unit)
    (wMisc : Action scope [] (.bits (w * nMisc)) → Action scope [] .unit) :
    List (Rule scope) × Rule scope :=
  ([rule s!"logic{w}" (wLogic (logic w x y)), rule s!"arith{w}" (wArith (arith w x y)),
    rule s!"shifts{w}" (wShifts (shifts w x y)), rule s!"ext{w}" (wExt (ext w x y)),
    rule s!"slices{w}" (wSlices (slices w x y)), rule s!"cats{w}" (wCats (cats w x y)),
    rule s!"reps{w}" (wReps (reps w x y)), rule s!"cmp{w}" (wCmp (cmp w x y)),
    rule s!"misc{w}" (wMisc (misc w x y))],
   rule s!"step{w}" (.seq (wx (nextX w x y)) (wy (nextY w x y))))

/-- The rules of 129 bits, on the registers from 3. -/
def at129 := rulesAt 129 (.rd .p0 3) (.rd .p0 4) (.wr .p0 3 ·) (.wr .p0 4 ·) (.wr .p0 5 ·)
  (.wr .p0 6 ·) (.wr .p0 7 ·) (.wr .p0 8 ·) (.wr .p0 9 ·) (.wr .p0 10 ·) (.wr .p0 11 ·)
  (.wr .p0 12 ·) (.wr .p0 13 ·)
/-- The rules of 192 bits, on the registers from 14. -/
def at192 := rulesAt 192 (.rd .p0 14) (.rd .p0 15) (.wr .p0 14 ·) (.wr .p0 15 ·) (.wr .p0 16 ·)
  (.wr .p0 17 ·) (.wr .p0 18 ·) (.wr .p0 19 ·) (.wr .p0 20 ·) (.wr .p0 21 ·) (.wr .p0 22 ·)
  (.wr .p0 23 ·) (.wr .p0 24 ·)
/-- The rules of 256 bits, on the registers from 25. -/
def at256 := rulesAt 256 (.rd .p0 25) (.rd .p0 26) (.wr .p0 25 ·) (.wr .p0 26 ·) (.wr .p0 27 ·)
  (.wr .p0 28 ·) (.wr .p0 29 ·) (.wr .p0 30 ·) (.wr .p0 31 ·) (.wr .p0 32 ·) (.wr .p0 33 ·)
  (.wr .p0 34 ·) (.wr .p0 35 ·)
/-- The rules of 300 bits, on the registers from 36. -/
def at300 := rulesAt 300 (.rd .p0 36) (.rd .p0 37) (.wr .p0 36 ·) (.wr .p0 37 ·) (.wr .p0 38 ·)
  (.wr .p0 39 ·) (.wr .p0 40 ·) (.wr .p0 41 ·) (.wr .p0 42 ·) (.wr .p0 43 ·) (.wr .p0 44 ·)
  (.wr .p0 45 ·) (.wr .p0 46 ·)
/-- The rules of 512 bits, on the registers from 47. -/
def at512 := rulesAt 512 (.rd .p0 47) (.rd .p0 48) (.wr .p0 47 ·) (.wr .p0 48 ·) (.wr .p0 49 ·)
  (.wr .p0 50 ·) (.wr .p0 51 ·) (.wr .p0 52 ·) (.wr .p0 53 ·) (.wr .p0 54 ·) (.wr .p0 55 ·)
  (.wr .p0 56 ·) (.wr .p0 57 ·)

/-- Every rule once: the results of each width, `narrow`, then the steps,
`k` and `z` last. -/
def rules : List (Rule scope) :=
  [at129, at192, at256, at300, at512].flatMap (·.1) ++
    [rule "narrow" (.wr .p0 2 narrow)] ++ [at129, at192, at256, at300, at512].map (·.2) ++
    [rule "stepK" (.seq (.wr .p0 0 (.binop .add (.binop .mul k (.const 25173)) (.const 13849)))
      (.wr .p0 1 (.binop .add (.binop .mul z (.const (BitVec.ofNat 200 (3 ^ 120))))
        (.unop (.zext 200) k))))]

/-- The registers as children of a node over their scope. -/
def regChildren : (l : List (String × Reg)) → Children (l.map fun (n, r) => (n, r.iface))
  | [] => .nil
  | (n, r) :: rest => .cons n (.reg r) (regChildren rest)

/-- Every rule once, in order. -/
def design : Design where
  name := "wideOps"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange _).map .rule)))
    (regChildren regs)

-- A `wide`'s operators print as the built-in ones do, but for a sign
-- extension, an arithmetic shift, a signed comparison, a bit test and a
-- shift by an amount that is not a constant; an amount of more than 128 bits
-- is `tuna::amount` of it.
#guard
  let ls := cppLines design
  ["tuna::sext(((wide<129>)((uint64_t)state.y129)), 64)", "tuna::slt(state.x129, state.y129)",
      "tuna::sel(state.x129, (state.k & 0x3ffull))", "(state.x129 << (state.k & 0x3ffull))",
      "tuna::ashr(state.x129, tuna::amount(state.z))",
      "((state.x129 * state.x129) + state.y129)"].all (fun c => ls.any (·.contains c)) &&
    ls.contains "    const uint64_t t_3 = tuna::amount(state.z);"

end wideOps

/-! ## `ports`: conflicts -/

namespace ports

/-- A counter whose bits say which rules act. -/
def s : Reg := .mk' (.bits 16) 0xace1
/-- Read and written through both ports. -/
def x : Reg := .mk' (.bits 8) 0
/-- Read and written through both ports. -/
def y : Reg := .mk' (.bits 8) 0x10
/-- Written by two rules, one of which may write it twice (α). -/
def z : Reg := .mk' (.bits 8) 0
/-- Four bytes, the entry at `a` holding `16 · a + 1`. -/
def m : Mem := { addr := 2, data := 8, clock := "clk", init := fun a => 0x10 * a.setWidth 8 + 1 }

/-- `s`, `x`, `y`, `z`, `m`. -/
def scope : Scope :=
  [("s", s.iface), ("x", x.iface), ("y", y.iface), ("z", z.iface), ("m", m.iface)]

/-- Bit `k` of `s`. -/
def bit {Γ : Ctx} (k : Nat) : Action scope Γ .bool := .unop (.slice k 1) (.rd .p0 0)

/-- `len` bits of `s` from `lo`. -/
def bits {Γ : Ctx} (lo len : Nat) : Action scope Γ (.bits len) := .unop (.slice lo len) (.rd .p0 0)

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- The rules, in schedule order, `step` last. -/
def rules : List (Rule scope) :=
  [rule "incX" (.ifThen (bit 0) (.wr .p0 1 (.binop .add (.rd .p0 1) (.const 1)))),
   rule "fwdX" (.ite (bit 1) (.wr .p0 2 (.rd .p1 1)) (.wr .p1 1 (.rd .p0 2))),
   rule "addY" (.ifThen (bit 2)
     (.let_ "v" (.rd .p1 1) (.wr .p1 2 (.binop .add (.var .here) (.rd .p1 2))))),
   rule "setX" (.ifThen (bit 3) (.wr .p0 1 (.const 0x42))),
   rule "either" (.ifThen (bit 4) (.ite (bit 5) (.wr .p0 1 (.const 1)) (.wr .p1 1 (.const 2)))),
   rule "twice"
     (.seq (.ifThen (bit 6) (.wr .p0 3 (.const 3))) (.ifThen (bit 7) (.wr .p1 3 (.const 4)))),
   rule "store" (.memWr .p0 4 (bits 8 2) (.rd .p0 2)),
   rule "load" (.wr .p0 3 (.memRd .p1 4 (bits 10 2))),
   rule "store1" (.ifThen (bit 12) (.memWr .p1 4 (bits 13 2) (.rd .p1 2))),
   rule "store0" (.ifThen (bit 15) (.memWr .p0 4 (.const 3) (.const 0x99))),
   rule "load0" (.ite (bit 14) .abort (.wr .p1 3 (.memRd .p0 4 (bits 0 2)))),
   rule "step" (.wr .p0 0 (.binop .add (.binop .mul (.rd .p0 0) (.const 25173)) (.const 13849)))]

/-- The rules over the registers and the memory. -/
def design : Design where
  name := "ports"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange _).map .rule)))
    (.cons "s" (.reg s) (.cons "x" (.reg x) (.cons "y" (.reg y) (.cons "z" (.reg z)
      (.cons "m" (.mem m) .nil)))))

-- `twice` may call `z` twice, so it checks a flag where the first call may
-- have set it.
#guard (cppLines design).contains
  "        if (alpha_z) { why = \"a second action call on z\"; goto rollback; }"

end ports

/-! ## `methods`: the top module's methods and a childless leaf -/

namespace methods

/-- What `bump` increments; even and odd in turn. -/
def v : Reg := .mk' (.bits 8) 3
/-- What `useHalf` writes. -/
def w : Reg := .mk' (.bits 8) 0

/-- A childless leaf's interface: `half`, which aborts on an odd number,
and `ping`, which does nothing. -/
def hIface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"half", .bits 8, .bits 8, "clk"⟩]
  actions := [⟨"ping", .unit, "clk"⟩]

/-- The leaf's methods, without rules or state. -/
def hBody : Body [] where
  iface := hIface
  rules := []
  values := (ValueBodies.cons (.ite (.unop (.slice 0 1) (.var .here)) .abort
      (.binop .lshr (.var .here) (.const 1#8))) .nil : ValueBodies [] hIface.values).get
  actions := (ActionBodies.cons .skip .nil : ActionBodies [] hIface.actions).get
  schedule := fun _ => []

/-- `v`, `w`, `h`. -/
def scope : Scope := [("v", v.iface), ("w", w.iface), ("h", hIface)]

/-- The design's outputs `get`, `bad`, `halfv` and its input `put`. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"get", .unit, .bits 8, "clk"⟩, ⟨"bad", .unit, .bits 8, "clk"⟩,
    ⟨"halfv", .bits 8, .bits 8, "clk"⟩]
  actions := [⟨"put", .bits 8, "clk"⟩]

/-- `get() = v.rd1` -/
def get : Action scope [("arg", .unit)] (.bits 8) := .rd .p1 0
/-- `bad() = w.wr0(7); v.rd0`: a value method that writes, so it fails. -/
def bad : Action scope [("arg", .unit)] (.bits 8) := .seq (.wr .p0 1 (.const 7)) (.rd .p0 0)
/-- `halfv(arg) = h.half(v.rd0 + arg)` -/
def halfv : Action scope [("arg", .bits 8)] (.bits 8) :=
  .call 2 0 (.binop .add (.rd .p0 0) (.var .here))
/-- `put(arg) = v.wr0(arg)` -/
def put : Action scope [("arg", .bits 8)] .unit := .wr .p0 0 (.var .here)

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- `useHalf`, `twice` (two action calls on `h`), `once`, `bump`. -/
def rules : List (Rule scope) :=
  [rule "useHalf" (.wr .p1 1 (.call 2 0 (.rd .p0 0))),
   rule "twice" (.seq (.act 2 0 .skip) (.act 2 0 .skip)),
   rule "once" (.act 2 0 .skip),
   rule "bump" (.wr .p1 0 (.binop .add (.rd .p1 0) (.const 1)))]

/-- The methods and rules, the methods in the schedule. -/
def body : Body scope where
  iface := iface
  rules := rules
  values :=
    (ValueBodies.cons get (.cons bad (.cons halfv .nil)) : ValueBodies scope iface.values).get
  actions := (ActionBodies.cons put .nil : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk"
    [.actionAt 0, .valueAt 0, .ruleAt 0, .valueAt 2, .ruleAt 1, .ruleAt 2, .valueAt 1, .ruleAt 3]

/-- The design: two registers and the childless leaf. -/
def design : Design where
  name := "methods"
  iface := iface
  top := .node' body
    (.cons "v" (.reg v) (.cons "w" (.reg w) (.cons "h" (.node hBody fun j => j.elim0) .nil)))

end methods

/-! ## `calls`: an extern with action methods -/

namespace calls

/-- An accumulator: `peek` reads it, `clear` empties it, and `add` adds
to it, refusing to overflow; `ticks`, on `clkB`, reads how many ticks it
has seen. It is on both clocks and connected to the resets of both. -/
def accIface : Interface where
  clocks := ["clk", "clkB"]
  resets := [⟨"rstSum", "clk", .sync, .high⟩, ⟨"rstTicks", "clkB", .async, .high⟩]
  values := [⟨"peek", .unit, .bits 8, "clk"⟩, ⟨"ticks", .unit, .bits 8, "clkB"⟩]
  actions := [⟨"clear", .unit, "clk"⟩, ⟨"add", .bits 8, "clk"⟩]

/-- The accumulator's meaning: its sum and how many ticks it has seen, of
either clock. The reset `rstSum` empties the sum and `rstTicks` forgets
the ticks. -/
def accDenot : Denot accIface where
  State := BitVec 8 × BitVec 8
  init := (0, 0)
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s.1
    | ⟨1, _⟩, s, _ => .ok s.2
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [accIface])
  action
    | ⟨0, _⟩, s, _ => .ok (0, s.2)
    | ⟨1, _⟩, s, v =>
      let v : BitVec 8 := v
      if (s.1 + v).ult s.1 then .error .abort else .ok (s.1 + v, s.2)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [accIface])
  reset q s :=
    let s := if q "rstSum" then (0, s.2) else s
    if q "rstTicks" then (s.1, 0) else s
  tick _ s := (s.1, s.2 + 1)
  format s := s!"(sum {Cpp.showValue s.1}, ticks {Cpp.showValue s.2})"

/-- The accumulator for the extern `acc`. -/
def oracle : Oracle := .ofList [("acc", ⟨accIface, accDenot⟩)]

/-- A counter whose bits say which rules act. -/
def k : Reg := .mk' (.bits 4) 0
/-- What `peek1` reads. -/
def x : Reg := .mk' (.bits 8) 0
/-- What `peek2` reads; `rstSum` resets it. -/
def y : Reg := .mk' (.bits 8) 0 (reset := some "rstSum")
/-- What `peekB` reads, the sum, on `clkB`; `rstTicks` resets it. -/
def z : Reg := .mk' (.bits 8) 0 (clock := "clkB") (reset := some "rstTicks")

/-- `k`, `x`, `y`, `acc`, `z`. -/
def scope : Scope :=
  [("k", k.iface), ("x", x.iface), ("y", y.iface), ("acc", accIface), ("z", z.iface)]

/-- Bit `i` of `k`. -/
def bit {Γ : Ctx} (i : Nat) : Action scope Γ .bool := .unop (.slice i 1) (.rd .p0 0)

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- Value calls before and after action calls, `clear` before and after
`add`, each twice, `step` last; and on `clkB`, where the extern ticks too,
`peekB`, which reads the sum across the clock domains. -/
def rules : List (Rule scope) :=
  [rule "peek1" (.wr .p0 1 (.call 3 0 .skip)),
   rule "clearer" (.ifThen (bit 1) (.act 3 0 .skip)),
   rule "adder"
     (.ifThen (bit 0) (.act 3 1 (.binop .mul (.unop (.zext 8) (.rd .p0 0)) (.const 0x23)))),
   rule "clear2" (.ifThen (bit 2) (.act 3 0 .skip)),
   rule "adder2" (.ifThen (bit 3) (.act 3 1 (.const 1))),
   rule "peek2" (.wr .p0 2 (.call 3 0 .skip)),
   rule "step" (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))),
   { name := "peekB", clock := "clkB", body := .wr .p0 4 (.call 3 0 .skip) }]

/-- The design's outputs, on `clkB`. -/
def iface : Interface where
  clocks := ["clk", "clkB"]
  resets := [⟨"rstSum", "clk", .sync, .high⟩, ⟨"rstTicks", "clkB", .async, .high⟩]
  values := [⟨"zplus", .bits 8, .bits 8, "clkB"⟩, ⟨"seen", .unit, .bits 8, "clkB"⟩]
  actions := []

/-- `zplus(arg) = z.rd0 + arg` -/
def zplus : Action scope [("arg", .bits 8)] (.bits 8) := .binop .add (.rd .p0 4) (.var .here)

/-- `seen() = acc.ticks()`, on `clkB`. -/
def seen : Action scope [("arg", .unit)] (.bits 8) := .call 3 1 .skip

/-- The rules, and `zplus` and `seen` on `clkB` before `peekB` writes `z`. -/
def body : Body scope where
  iface := iface
  rules := rules
  values := (ValueBodies.cons zplus (.cons seen .nil) : ValueBodies scope iface.values).get
  actions := (ActionBodies.nil : ActionBodies scope iface.actions).get
  schedule := Body.perClock
    [("clk", [.ruleAt 0, .ruleAt 1, .ruleAt 2, .ruleAt 3, .ruleAt 4, .ruleAt 5, .ruleAt 6]),
     ("clkB", [.valueAt 0, .valueAt 1, .ruleAt 7])]

/-- The rules over the registers and the extern, on two clocks, with a
synchronous reset on `clk` and an asynchronous one on `clkB`, both of
which reach the extern, which is connected to both. -/
def design : Design where
  name := "calls"
  iface := iface
  top := .node' body
    (.cons "k" (.reg k) (.cons "x" (.reg x) (.cons "y" (.reg y)
      (.cons "acc" (.extern "acc" accIface []) (.cons "z" (.reg z) .nil)))))

end calls

/-! ## `corners`: code that is easy to get wrong -/

namespace corners

/-- A counter, named as a C++ keyword. -/
def int : Reg := .mk' (.bits 8) 1
/-- Named as no identifier. -/
def ab : Reg := .mk' (.bits 8) 0
/-- Named as the model's log. -/
def log : Reg := .mk' (.bits 8) 0
/-- A memory with one entry. -/
def m0 : Mem := .mk' 0 8 0x5a
/-- A memory whose entries have no bits. -/
def m1 : Mem := .mk' 2 0 0
/-- What the wide input writes and the wide output reads. -/
def wide : Reg := .mk' (.bits 100) 0

/-- `int`, `a.b`, `log`, `m0`, `m1`, `wide`. -/
def scope : Scope :=
  [("int", int.iface), ("a.b", ab.iface), ("log", log.iface), ("m0", m0.iface), ("m1", m1.iface),
   ("wide", wide.iface)]

/-- Bit `k` of `int`. -/
def bit {Γ : Ctx} (k : Nat) : Action scope Γ .bool := .unop (.slice k 1) (.rd .p0 0)

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- A `let` read only after an abort; an abort inside an operand; an `if`
both of whose branches abort; a name bound twice; a value nothing reads;
a 0-bit address and 0-bit entries; a rule named with a quote, last. -/
def rules : List (Rule scope) :=
  [rule "dead-let"
     (.let_ "x" (.binop .add (.rd .p0 0) (.const 1)) (.seq .abort (.wr .p0 1 (.var .here)))),
   rule "abort-operand" (.wr .p0 1 (.binop .add (.rd .p0 0)
     (.ite (bit 0) (.seq .abort (.const 1)) (.const 2)))),
   rule "both-abort" (.ifThen (bit 1) (.ite (bit 2) .abort .abort)),
   rule "shadow" (.let_ "v" (.rd .p0 0) (.let_ "v" (.binop .add (.var .here) (.const 3))
     (.wr .p0 2 (.var .here)))),
   rule "unused" (.let_ "u" (.binop .mul (.rd .p0 0) (.rd .p0 0)) (.wr .p1 2 (.const 9))),
   rule "m0w" (.memWr .p0 3 (.const 0) (.binop .add (.memRd .p1 3 (.const 0)) (.rd .p0 0))),
   rule "m1" (.seq (.memWr .p0 4 (.unop (.slice 0 2) (.rd .p0 0)) (.const 0))
     (.let_ "e" (.memRd .p1 4 (.const 1)) .skip)),
   rule "q\"uote" (.wr .p1 0 (.binop .add (.rd .p1 0) (.const 1)))]

/-- What the environment reads: a value of no bits, `arg` plus `a.b`, and
128 bits; and what it writes, 100 bits. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"unitv", .unit, .unit, "clk"⟩, ⟨"echo", .bits 8, .bits 8, "clk"⟩,
    ⟨"wget", .bits 128, .bits 128, "clk"⟩]
  actions := [⟨"wset", .bits 100, "clk"⟩]

/-- `unitv() = m1.rd0(int.rd0[0:2])` -/
def unitv : Action scope [("arg", .unit)] .unit := .memRd .p0 4 (.unop (.slice 0 2) (.rd .p0 0))
/-- `echo(arg) = arg + a.b.rd1` -/
def echo : Action scope [("arg", .bits 8)] (.bits 8) := .binop .add (.var .here) (.rd .p1 1)
/-- `wget(arg) = zext[128](wide.rd1) + arg`: what `wset` wrote, forwarded. -/
def wget : Action scope [("arg", .bits 128)] (.bits 128) :=
  .binop .add (.unop (.zext 128) (.rd .p1 5)) (.var .here)
/-- `wset(arg) = wide.wr0(arg)` -/
def wset : Action scope [("arg", .bits 100)] .unit := .wr .p0 5 (.var .here)

/-- The rules, then the outputs, then `q"uote`, then the wide input and
output. -/
def body : Body scope where
  iface := iface
  rules := rules
  values :=
    (ValueBodies.cons unitv (.cons echo (.cons wget .nil)) : ValueBodies scope iface.values).get
  actions := (ActionBodies.cons wset .nil : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk"
    [.ruleAt 0, .ruleAt 1, .ruleAt 2, .ruleAt 3, .ruleAt 4, .ruleAt 5, .ruleAt 6, .valueAt 0,
     .valueAt 1, .ruleAt 7, .actionAt 0, .valueAt 2]

/-- The design. -/
def design : Design where
  name := "corners"
  iface := iface
  top := .node' body (.cons "int" (.reg int) (.cons "a.b" (.reg ab) (.cons "log" (.reg log)
    (.cons "m0" (.mem m0) (.cons "m1" (.mem m1) (.cons "wide" (.reg wide) .nil))))))

#guard
  let ls := cppLines design
  -- Locals that nothing reads are left out, and so is the code after a
  -- certain failure.
  !ls.any (·.contains "const uint64_t x = ") && !ls.any (·.contains "const uint64_t u = ") &&
    ls.contains "    const uint64_t v_1 = ((v + 0x3ull) & 0xffull);" &&
    ls.contains "    if (rule_q_uote()) { if (rep) rep->fired.push_back(\"q\\\"uote\"); }" &&
    -- `wide` is the type of values of more than 128 bits, so a register
    -- named so is `wide_`.
    ls.contains ("  u128 wide_ = ((u128)0x0ull);  // reg wide : bits 100 @clk = " ++
      "0x0000000000000000000000000#100")

end corners

/-! ## `bigMem`: a memory of `2 ^ 12` entries -/

/-- A memory's line of the trace without its digest: the entries it lists. -/
def memListing (l : String) : String := (l.splitOn " #fnv64").headD ""

/-- Whether a trace shows writes beyond the entries of `m` that it lists by
the digest alone: in some cycle, the listing stays as it was and the digest
changes. -/
def digestOnly (trace : String) : Bool :=
  let ms := (trace.splitOn "\n").filter (·.startsWith "  m = ")
  (ms.zip ms.tail).any fun (a, b) => a != b && memListing a == memListing b

/-- Whether some rule fails in some cycle of a trace. -/
def someFails (trace : String) : Bool := (trace.splitOn "; failed").length > 1

namespace bigMem

/-- An address that visits every entry in 4096 cycles: a linear
congruential sequence of full period (multiplier 1 modulo 4, odd
increment). -/
def k : Reg := .mk' (.bits 12) 0x123
/-- What `gather` adds up. -/
def acc : Reg := .mk' (.bits 16) 0
/-- 4096 entries of 16 bits: `0xbeef`, but `2531 · a` at the 64 addresses
`a` that are 37 modulo 64, so that the most common value is not 0 and the
contents are sparse. -/
def m : Mem where
  addr := 12
  data := 16
  clock := "clk"
  init a := if a.toNat % 64 = 37 then BitVec.ofNat 16 (a.toNat * 2531) else 0xbeef

/-- `k`, `acc`, `m`. -/
def scope : Scope := [("k", k.iface), ("acc", acc.iface), ("m", m.iface)]

/-- `k` as read through port 0. -/
def kv {Γ : Ctx} : Action scope Γ (.bits 12) := .rd .p0 0

/-- Bit `i` of `k`. -/
def bit {Γ : Ctx} (i : Nat) : Action scope Γ .bool := .unop (.slice i 1) kv

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- `scatter` writes entry `k` and `far`, every other cycle, entry `4095 -
k`, nearly always beyond the 256 entries that the trace lists; `gather`
reads entry `k ^ 0xabc` through port 1, the initial contents or what an
earlier cycle wrote; `clash` writes through port 0 again, which fails,
when bit 1 of `k` is set; `step` moves `k` on. -/
def rules : List (Rule scope) :=
  [rule "scatter" (.memWr .p0 2 kv (.binop .add (.rd .p0 1) (.unop (.zext 16) kv))),
   rule "gather"
     (.wr .p0 1 (.binop .add (.rd .p0 1) (.memRd .p1 2 (.binop .xor kv (.const 0xabc))))),
   rule "far" (.ifThen (bit 0) (.memWr .p1 2 (.unop .not kv) (.unop (.zext 16) kv))),
   rule "clash" (.ifThen (bit 1) (.memWr .p0 2 (.const 0x100) (.const 0x5555))),
   rule "step" (.wr .p0 0 (.binop .add (.binop .mul kv (.const 5)) (.const 0x2b7)))]

/-- The rules over `k`, `acc` and `m`. -/
def design : Design where
  name := "bigMem"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange _).map .rule)))
    (.cons "k" (.reg k) (.cons "acc" (.reg acc) (.cons "m" (.mem m) .nil)))

-- The contents are 0xbeef and 64 entries that differ: the C++ fills the
-- array and then writes those 64 from a table, and so does the
-- SystemVerilog's `initial` block, four a line.
#guard m.image.default == 0xbeef && m.image.exceptions.size == 64
#guard
  let ls := cppLines design
  ls.contains "      static const struct { uint32_t a; uint16_t v; } init[64] = {" &&
    ls.contains "      this->m.fill(0xbeefull);"
#guard
  let ls := (design.toVerilog.toOption.getD "").splitOn "\n"
  ls.contains "  logic [15:0] m [0:4095];" &&
    ls.contains "    for (int a = 0; a < 4096; a++) m[a] = 16'hbeef;" &&
    ls.contains "    m[37] = 16'h6dcf; m[101] = 16'he68f; m[165] = 16'h5f4f; m[229] = 16'hd80f;"

-- The trace shows writes beyond the entries it lists by the digest alone:
-- in some cycle, the listing stays as it was and the digest changes. And
-- some rule fails in some cycle.
#guard
  let trace := Cpp.runPlain .fjfj .empty design 32
  digestOnly trace && someFails trace

-- And a difference in one entry far beyond the listing, entry 3000,
-- changes the digest, and nothing else of what the trace prints.
#guard
  let f := m.init
  let g := Mem.update (m := m) f 3000 0x1234
  Cpp.memDigest f != Cpp.memDigest g && Cpp.showMem f != Cpp.showMem g &&
    memListing (Cpp.showMem f) == memListing (Cpp.showMem g)

end bigMem

/-! ## `wideState`: `wide` values in state, methods and externs -/

namespace wideState

/-- A ring of 256 bits: `peek` reads it xored with its argument's low
bits, `push` shifts it up by a word and xors its argument in, refusing an
argument whose top bit is set, and every tick adds 1 to it. -/
def ringIface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"peek", .bits 300, .bits 256, "clk"⟩]
  actions := [⟨"push", .bits 192, "clk"⟩]

/-- The ring's meaning (Test/WideExterns.cpp implements it in C++). -/
def ringDenot : Denot ringIface where
  State := BitVec 256
  init := 0x0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef#256
  rules := []
  value
    | ⟨0, _⟩, s, a => .ok (s ^^^ (a : BitVec 300).setWidth 256)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [ringIface])
  action
    | ⟨0, _⟩, s, v =>
      let v : BitVec 192 := v
      if v.msb then .error .abort else .ok ((s <<< 64) ^^^ v.setWidth 256)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [ringIface])
  reset _ s := s
  tick _ s := s + 1
  format s := Cpp.showValue s

/-- The ring for the extern `ring`. -/
def oracle : Oracle := .ofList [("ring", ⟨ringIface, ringDenot⟩)]

/-- A counter that says where and what to write. -/
def n : Reg := .mk' (.bits 16) 0x1d2c
/-- 512 bits, which `gather` moves on. -/
def big : Reg := .mk' (.bits 512) (BitVec.ofNat 512 (7 ^ 180))
/-- 512 entries of 256 bits: `3 ^ 160` (modulo `2 ^ 256`), but `a · 7 ^ 90`
at the addresses `a` that are 5 modulo 37, so that the contents are sparse
and of wide values. -/
def m : Mem where
  addr := 9
  data := 256
  clock := "clk"
  init a := if a.toNat % 37 = 5 then BitVec.ofNat 256 (a.toNat * 7 ^ 90)
    else BitVec.ofNat 256 (3 ^ 160)
/-- What the input `put` writes, 200 bits. -/
def held : Reg := .mk' (.bits 200) (BitVec.ofNat 200 (5 ^ 80))
/-- What `look` saw. -/
def seen : Reg := .mk' (.bits 256) 0

/-- `n`, `big`, `m`, `held`, `ring`, `seen`. -/
def scope : Scope :=
  [("n", n.iface), ("big", big.iface), ("m", m.iface), ("held", held.iface),
   ("ring", ringIface), ("seen", seen.iface)]

/-- `slice[lo,len](x)`. -/
def sl {Γ : Ctx} {k : Nat} (lo len : Nat) (x : Action scope Γ (.bits k)) :
    Action scope Γ (.bits len) :=
  .unop (.slice lo len) x

/-- `x` zero-extended to `w` bits. -/
def zx {Γ : Ctx} {k : Nat} (w : Nat) (x : Action scope Γ (.bits k)) : Action scope Γ (.bits w) :=
  .unop (.zext w) x

/-- `n.rd0`. -/
def nv {Γ : Ctx} : Action scope Γ (.bits 16) := .rd .p0 0
/-- `big.rd0`. -/
def bigv {Γ : Ctx} : Action scope Γ (.bits 512) := .rd .p0 1
/-- `held.rd1`: what `put` wrote in the cycle, forwarded, or what `held`
holds. -/
def heldv {Γ : Ctx} : Action scope Γ (.bits 200) := .rd .p1 3
/-- Bit `i` of `n`. -/
def bit {Γ : Ctx} (i : Nat) : Action scope Γ .bool := .unop (.slice i 1) nv
/-- An address that is at least 256 every other time. -/
def addr {Γ : Ctx} : Action scope Γ (.bits 9) := .binop .xor (sl 0 9 nv) (.const 0x100)

/-- A rule on `clk`. -/
def rule (name : String) (body : Action scope [] .unit) : Rule scope :=
  { name, clock := "clk", body }

/-- `scatter` writes 256 bits of `big` and `held` at `addr`, often beyond
the entries the trace lists; `look` calls `ring.peek` with 300 bits in a
branch, the other one a slice of `big`; `push` pushes 192 bits of `big`,
which the ring refuses if their top bit is set; `gather` reads through
port 1 the entry `scatter` wrote, forwarded, or another one, into `big`;
`far` writes the entry at `~n` through port 1; `clash` writes through port
0 again, which fails; `step` moves `n` on. -/
def rules : List (Rule scope) :=
  [rule "scatter" (.memWr .p0 2 addr (.binop .xor (sl 0 256 bigv) (zx 256 heldv))),
   rule "look" (.wr .p0 5 (.ite (.binop .sel bigv (sl 0 10 nv))
     (.call 4 0 (zx 300 (.binop .concat heldv (sl 0 100 bigv)))) (sl 7 256 bigv))),
   rule "push" (.ifThen (bit 2) (.act 4 0 (sl 0 192 bigv))),
   rule "gather" (.wr .p0 1 (.binop .add (.binop .mul bigv (.const 3))
     (zx 512 (.memRd .p1 2 (.ite (bit 5) addr (sl 3 9 nv)))))),
   rule "far" (.ifThen (bit 0) (.memWr .p1 2 (.unop .not (sl 0 9 nv))
     (.binop .xor (.unop (.repeat 16) nv) (zx 256 heldv)))),
   rule "clash" (.ifThen (bit 1) (.memWr .p0 2 (.const 0x1ff)
     (.const (BitVec.ofNat 256 (2 ^ 255 + 1))))),
   rule "step" (.wr .p0 0 (.binop .add (.binop .mul nv (.const 25173)) (.const 13849)))]

/-- The input `put` of 200 bits and the output `get`, which takes 200 bits
and returns 512. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"get", .bits 200, .bits 512, "clk"⟩]
  actions := [⟨"put", .bits 200, "clk"⟩]

/-- `get(arg) = big.rd0 ^ (zext[512](arg) << 100)` -/
def get : Action scope [("arg", .bits 200)] (.bits 512) :=
  .binop .xor bigv (.binop .shl (zx 512 (.var .here)) (.const 100#8))
/-- `put(arg) = held.wr0(arg)` -/
def put : Action scope [("arg", .bits 200)] .unit := .wr .p0 3 (.var .here)

/-- The rules, after `put` and `get`. -/
def body : Body scope where
  iface := iface
  rules := rules
  values := (ValueBodies.cons get .nil : ValueBodies scope iface.values).get
  actions := (ActionBodies.cons put .nil : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk"
    [.actionAt 0, .valueAt 0, .ruleAt 0, .ruleAt 1, .ruleAt 2, .ruleAt 3, .ruleAt 4, .ruleAt 5,
     .ruleAt 6]

/-- The design. -/
def design : Design where
  name := "wideState"
  iface := iface
  top := .node' body (.cons "n" (.reg n) (.cons "big" (.reg big) (.cons "m" (.mem m)
    (.cons "held" (.reg held) (.cons "ring" (.extern "ring" ringIface []) (.cons "seen" (.reg seen)
      .nil))))))

-- An extern's methods take and return their arguments and results in the
-- types of their widths, `wide` ones above 128 bits; so do the design's
-- methods, its inputs, and what the report holds of its outputs, in a `wide`
-- of the widest. A memory of `wide` entries is an array of them.
#guard
  let ls := cppLines design
  ["  virtual bool ring_peek(wide<300>, wide<256>& ret) { ret = {}; return true; }",
    "  virtual bool ring_push(wide<192>) { return true; }",
    "  bool value_get(wide<200> arg, wide<512>& ret) {",
    "  wide<200> put_arg = {};",
    "    in.put_arg = (wide<200>)e.in_args[0];",
    "  std::array<value_of<wide<512>>, 1> values{};",
    "      if (rep) rep->values[0] = value_of<wide<512>>{true, ok, ret, ok ? nullptr : why};",
    "  std::array<wide<256>, 512> m;  // mem m : [bits 9] bits 256 @clk",
    "      static const struct { uint32_t a; wide<256> v; } init[14] = {",
    "      wide<256> v = {};",
    "      acc.m.addr0 = ((uint64_t)(t >> 256));",
    "      acc.m.data0 = ((wide<256>)t);"].all ls.contains

-- The trace lists the first 256 entries of `m` and digests all 512, which
-- `scatter` and `far` write beyond the listing; and some rule fails in
-- some cycle.
#guard
  let trace := Cpp.runPlain .fjfj oracle design 32
  digestOnly trace && someFails trace

-- Its testbench drives and reads the values of more than 64 bits through
-- Verilator's arrays of 32-bit words, as the prelude's `wide` values.
#guard
  let ls := ((Testbench.program design).toOption.getD "").splitOn "\n"
  ["    vl_set(top.get_arg, e.out_args[0]);", "    vl_set(top.put_arg, e.in_args[0]);",
    "      if (top.get_ok) std::printf(\"; %s = %s\", \"get\", " ++
      "hex(vl_wide<512>(top.get_ret), 512).c_str());",
    "    std::printf(\"  %s = %s\\n\", \"big\", " ++
      "hex(vl_wide<512>(r.wideState__DOT__big), 512).c_str());",
    "      static std::array<wide<256>, 512> m;",
    "      for (std::size_t i = 0; i < m.size(); i++) m[i] = vl_wide<256>(r.wideState__DOT__m[i]);"].all
    ls.contains

end wideState

/-! ## `bramTest`: the library's block RAM and ROM -/

namespace bramTest

/-- The design, in the concrete syntax: `ram` is a `bram` of `2 ^ 9` words
of 8 bits, `rom` one of `2 ^ 8` words of 32 bits without a write, its image
the first words of the prototype's CPU's boot image. `fill` writes `p +
0x10` at `p` in the first eight cycles, and in the ninth `0x55` at 3, which
`access` reads in that cycle (it gets `0x13`, the word before the write)
and the next (`0x55`); in the eleventh it reads 200, never written (0), and
otherwise `(p - 1) & 7`, the address written in the cycle before. `observe` takes both output registers, so `got` is the
word read in the cycle before, and `total`, an output, the sum of the ROM's
words read. `peek` reads the RAM's output register,
and `poke` writes it, which aborts in a cycle in which `fill` wrote. `rst`
puts `phase` back to 0, and leaves both memories and their output
registers as they are. -/
def text : String :=
  "design bramTest\n" ++
  "module top @(clk, rst : sync @clk) : { value peek : unit -> bits 8 @clk; value total : unit -> bits 32 @clk; action poke : bits 17 @clk }\n" ++
  "  reg phase : bits 8 @clk = 0 reset rst\n" ++
  "  reg got : bits 8 @clk = 0\n" ++
  "  reg acc : bits 32 @clk = 0\n" ++
  "  extern ram = bram : { value read_resp : unit -> bits 8 @clk; action read_req : bits 9 @clk; action write : bits 17 @clk } @(clk, rst)\n" ++
  "  extern rom = bram : { value read_resp : unit -> bits 32 @clk; action read_req : bits 8 @clk } @(clk, rst) = [0xa20, 0x10004030, 0x1420, 0x10004130, 0x1e20, 0x10004230, 0x2820, 0x10004330]\n" ++
  "  rule observe @clk =\n" ++
  "    got.wr0(ram.read_resp);\n" ++
  "    acc.wr0(acc.rd0 + rom.read_resp)\n" ++
  "  rule access @clk =\n" ++
  "    let p = phase.rd0 in\n" ++
  "    if p == 10 then ram.read_req(200)\n" ++
  "    else if (p == 8) | (p == 9) then ram.read_req(3)\n" ++
  "    else ram.read_req(zext[9]((p - 1) & 7));\n" ++
  "    rom.read_req(p)\n" ++
  "  rule fill @clk =\n" ++
  "    let p = phase.rd0 in\n" ++
  "    if p <u 8 then ram.write(zext[9](p), p + 0x10)\n" ++
  "    else if p == 8 then ram.write(3#9, 0x55#8)\n" ++
  "  rule step @clk =\n" ++
  "    phase.wr0(phase.rd0 + 1)\n" ++
  "  method peek(arg) =\n" ++
  "    ram.read_resp\n" ++
  "  method total(arg) =\n" ++
  "    acc.rd0\n" ++
  "  method poke(arg) =\n" ++
  "    ram.write(arg)\n" ++
  "  schedule clk = [value total; observe; value peek; access; fill; action poke; step]\n"

/-- `text`, elaborated. -/
def design : Design := (Design.parse text).toOption.getD collatz.design

#guard design.name == "bramTest"
-- Both are the library's `bram`, the RAM with a write and the ROM without,
-- and neither is unbound.
#guard design.externs.map (fun (p, e, I, _) =>
    ((Externs.find? e I).map fun (x, ps, c) => (p, x.name, ps, c))) ==
  [some (["ram"], "bram", Externs.Bram.params 9 8, "clk"),
   some (["rom"], "bram", Externs.Bram.params 8 32 false, "clk")]
#guard Externs.unbound [] design == []
-- It prints with the ROM's image in the sparse form, and reads back as it
-- printed.
#guard design.toString.contains "      = [default 0; 0: 0xa20, 1: 0x10004030, 2: 0x1420,"
#guard (Design.parse design.toString).toOption.map (·.toString) == some design.toString
-- The cycles: `got` is the word read in the cycle before, `acc` the sum of
-- the ROM's words read.
#guard
  let trace := Cpp.runPlain .fjfj Externs.oracle design 14
  let lines := trace.splitOn "\n"
  -- The initial state, then a line per cycle. The ninth cycle reads 3 and
  -- writes 0x55 there: the tenth sees 0x13, the word before the write, the
  -- eleventh 0x55, and the twelfth 0, from 200, never written.
  (lines.filter (·.startsWith "  got = ")).take 13 ==
    ["  got = 0x00#8", "  got = 0x00#8", "  got = 0x00#8", "  got = 0x10#8", "  got = 0x11#8",
     "  got = 0x12#8", "  got = 0x13#8", "  got = 0x14#8", "  got = 0x15#8", "  got = 0x16#8",
     "  got = 0x13#8", "  got = 0x55#8", "  got = 0x00#8"]
-- Its C++ binds the provider, a template of the widths, and constructs the
-- ROM with its image.
#guard
  let ls := cppLines design
  ["  ::tuna::ext::bram<9, 8> ram_impl;",
   "  ::tuna::ext::bram<8, 32> rom_impl{{0x0ull, 0xa20ull}, {0x1ull, 0x10004030ull}, " ++
     "{0x2ull, 0x1420ull}, {0x3ull, 0x10004130ull}, {0x4ull, 0x1e20ull}, " ++
     "{0x5ull, 0x10004230ull}, {0x6ull, 0x2820ull}, {0x7ull, 0x10004330ull}};"].all ls.contains
-- Its SystemVerilog instantiates `tuna_bram` with the widths, and the ROM
-- with the file of its image, which `tuna images` writes.
#guard
  let ls := (design.toVerilog.toOption.getD "").splitOn "\n"
  ["  tuna_bram #(.ADDR(9), .DATA(8)) ram (",
   "  tuna_bram #(.ADDR(8), .DATA(32), .INIT_FILE(\"bramTest_rom.hex\")) rom ("].all ls.contains
#guard (Driver.exec ["images", "bramTest", "out"] [] [.of design]).files.map (·.1) ==
  ["out/bramTest_rom.hex"]
-- The file is every word of the ROM, which the reader reads back as the image.
#guard match (Driver.exec ["images", "bramTest", "out"] [] [.of design]).files with
  | [(_, text)] =>
    (text.splitOn "\n").length == 2 ^ 8 + 3 &&
      (match MemFile.read "rom.hex" text 8 32 with
       | .ok img => img == [(0, 0xa20), (1, 0x10004030), (2, 0x1420), (3, 0x10004130),
           (4, 0x1e20), (5, 0x10004230), (6, 0x2820), (7, 0x10004330)]
       | .error _ => false)
  | _ => false
-- A design without an image has no file.
#guard (Driver.exec ["images", "collatz", "out"]).files == [] &&
  (Driver.exec ["images", "collatz", "out"]).out == ""

end bramTest

-- A memory of 4 entries, all different, is initialized entry by entry.
#guard (cppLines ports.design).contains "      static const uint8_t init[4] = {"

/-- The designs of this file, with their oracles. -/
def designs : List Entry :=
  [.of ops.design, .of ports.design, .of methods.design, .of calls.design calls.oracle,
   .of corners.design, .of bigMem.design, .of wideOps.design,
   .of wideState.design wideState.oracle, .of bramTest.design]

-- Every design compiles, and in each, some rule fails in some cycle but
-- in `ops` and `wideOps`, where every rule fires in every cycle (`bigMem`
-- and `wideState` are checked with their traces above).
#guard designs.all fun e => e.design.toCpp.toOption.isSome
#guard designs.all fun e =>
  ["ops", "wideOps", "bigMem", "wideState", "bramTest"].contains e.name ||
    someFails (Cpp.runPlain .fjfj e.oracle e.design 32)
#guard !someFails (Cpp.runPlain .fjfj .empty ops.design 32)
#guard !someFails (Cpp.runPlain .fjfj .empty wideOps.design 32)
-- The trace of `methods` shows a value method that writes, a childless
-- leaf's method aborting, and a second action call on the leaf.
#guard ((Cpp.runPlain .fjfj .empty methods.design 2).splitOn "\n").take 6 ==
  ["initial", "  v = 0x03#8", "  w = 0x00#8",
   "tick 1 clk: fired once bump; failed useHalf (in h.half: abort) twice (a second action " ++
     "call on h); get = 0x03#8; bad failed: value method bad calls an action method of w; " ++
     "halfv failed: in h.half: abort",
   "  v = 0x04#8", "  w = 0x00#8"]

end Tuna.CppTest

-- The designs of this file have names of their own, which no example has.
#guard (Examples.all ++ Tuna.CppTest.designs).map (·.name) |>.Nodup

open Tuna Tuna.CppTest in
/-- The `tuna` program (`Driver.main`) on the examples and the designs of
this file, so that the `sim-*` targets run both programs alike: `cpp
--flatten <design>` prints the design's C++ model, `run --plain --flatten
<design> [<cycles>] [--stimulus <file>]` its plain trace, `verilog
--externs <design>` its SystemVerilog with the library's modules, for
elaborating it by hand, and `list` the names. -/
def main (args : List String) : IO UInt32 :=
  Driver.main args (Examples.all ++ designs)
