-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Examples
-- Lets `#guard` run the examples while this module elaborates.
meta import Tuna.Examples

/-!
# The example designs

That `Tuna.Examples` elaborates at all is the main test: every program is
well typed against its scope. These check that the syntax says what the
paper's programs say: which methods each rule calls, in which order, and
where the registers, externs and rules of each tree are.

Calls are compared as (instance, method) pairs of numbers. A register's
methods are `rd0`, `rd1` (values 0, 1) and `wr0`, `wr1` (actions 0, 1).
-/

open Tuna Tuna.Examples

/-! ## Kôika §2.1 -/

#guard increment.increment.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard increment.increment.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard increment.increment.body.size == 7
example : increment.increment.body.size = 7 := by decide

-- Reads of `r` then `s`, writes of `s` then `r`.
#guard swap.swap.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0), (1, 0)]
#guard swap.swap.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 0), (0, 0)]

-- The abort is dynamic: the syntax has none.
#guard aborts.aborts.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0), (1, 0), (1, 0)]
#guard aborts.aborts.body.valueCalls.isEmpty
#guard !aborts.aborts.body.hasAbort
#guard aborts.aborts.body.size == 8

#guard conditionalAbort.conditional_abort.body.valueCalls.map (fun (i, m) => (i.val, m)) ==
  [(0, 0), (1, 0)]
#guard conditionalAbort.conditional_abort.body.actionCalls.map (fun (i, m) => (i.val, m)) ==
  [(2, 0), (2, 0)]
#guard !conditionalAbort.conditional_abort.body.hasAbort

#guard collatz.divide.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard collatz.multiply.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard collatz.body.rules.map (·.name) == ["divide", "multiply"]

/-! ## Kôika §2.2 and §2.3 -/

-- The EHR version moves `multiply` to port 1.
#guard collatzEhr.divide.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard collatzEhr.divide.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard collatzEhr.multiply.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard collatzEhr.multiply.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]

#guard fwd.inc_r.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard fwd.check_r.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard fwd.check_r.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 0)]

#guard blocked.read_r.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard blocked.read_r.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 0)]

/-- The rule positions a schedule lists, in order. -/
def ruleOrder {S : Scope} {I : Interface} {n : Nat} (items : List (SchedItem S I n)) :
    List Nat :=
  items.filterMap fun
    | .rule i => some i.val
    | _ => none

#guard ruleOrder (blocked.body.schedule "clk") == [0, 1]
#guard ruleOrder (parallel.body.schedule "clk") == [1, 0]
#guard ruleOrder (fwd.body.schedule "clk") == [0, 1]

/-! ## Kôika §4 -/

#guard oraat.incr.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard oraat.incr.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard oraat.copy.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard oraat.copy.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 0)]
#guard oraat.decr.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard oraat.decr.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard ruleOrder (oraat.body.schedule "clk") == [0, 1, 2]

/-! ## Kôika §5 -/

-- `clock.rd0` twice, then the extern `input_stream` (5).
#guard pipeline.feed_pipeline.body.valueCalls.map (fun (i, m) => (i.val, m)) ==
  [(0, 0), (0, 0), (5, 0)]
#guard pipeline.feed_pipeline.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0), (1, 0)]
#guard pipeline.feed_pipeline.body.size == 10
-- `empty.rd0`, `r.rd0`, `f2`; then `out.wr0`, `empty.wr0`.
#guard pipeline.do_f2.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(3, 0), (2, 0), (7, 0)]
#guard pipeline.do_f2.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(4, 0), (3, 0)]
-- `empty.rd1`, `input.rd1`, `f1`; then `empty.wr1`, `r.wr0`.
#guard pipeline.do_f1.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(3, 1), (1, 1), (6, 0)]
#guard pipeline.do_f1.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(3, 1), (2, 0)]
#guard pipeline.do_f2.body.hasAbort && pipeline.do_f1.body.hasAbort
#guard !pipeline.feed_pipeline.body.hasAbort
#guard ruleOrder (pipeline.body.schedule "clk") == [0, 1, 2]

#guard pipeline.design.regs.map (·.1) == [["clock"], ["input"], ["r"], ["empty"], ["out"]]
#guard pipeline.design.externs ==
  [(["input_stream"], "input_stream", byteFunction, []), (["f1"], "f1", byteFunction, []),
   (["f2"], "f2", byteFunction, [])]
#guard pipeline.design.rules ==
  [([], "feed_pipeline", "clk"), ([], "do_f2", "clk"), ([], "do_f1", "clk")]
#guard pipeline.design.size == 9

/-! ## A module with methods -/

#guard !fifo1.first.hasActionCall && fifo1.first.hasAbort
#guard !fifo1.canEnq.hasActionCall && !fifo1.canDeq.hasActionCall
#guard fifo1.canEnq.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard fifo1.enq.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard fifo1.enq.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 0), (0, 1)]
#guard fifo1.deq.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]

-- The body's method functions are the bodies listed, at their positions.
example : fifo1.body.values ⟨0, by decide⟩ = fifo1.first := rfl
example : fifo1.body.values ⟨2, by decide⟩ = fifo1.canDeq := rfl
example : fifo1.body.actions ⟨1, by decide⟩ = fifo1.enq := rfl

-- `enq` (action 1) and the counter; `first` (value 0), `deq` (action 0) and the sink.
#guard fifoPipe.produce.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 1), (1, 0)]
#guard fifoPipe.produce.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(1, 0), (1, 0)]
#guard fifoPipe.consume.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard fifoPipe.consume.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(2, 0), (0, 0)]
#guard ruleOrder (fifoPipe.body.schedule "clk") == [1, 0]
#guard (fifoPipe.body.schedule "clk").length == 3

#guard fifoPipe.design.regs.map (·.1) == [["q", "valid"], ["q", "data"], ["counter"], ["sink"]]
#guard fifoPipe.design.rules == [([], "produce", "clk"), ([], "consume", "clk")]
#guard fifoPipe.design.externs.isEmpty
#guard fifoPipe.design.size == 6

-- `fifoPipe2`: the same rules over `fifo2`, whose `move` is a rule of `q`
-- that reads `q1`'s head and calls `q2.enq` and `q1.deq`.
example : fifo2.body.values ⟨0, by decide⟩ = fifo2.first := rfl
example : fifo2.body.actions ⟨1, by decide⟩ = fifo2.enq := rfl
#guard fifo2.move.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard fifo2.move.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 1), (0, 0)]
#guard ruleOrder (fifoPipe2.body.schedule "clk") == [1, 0]
#guard fifoPipe2.design.regs.map (·.1) ==
  [["q", "q1", "valid"], ["q", "q1", "data"], ["q", "q2", "valid"], ["q", "q2", "data"],
   ["counter"], ["sink"]]
#guard fifoPipe2.design.rules ==
  [([], "produce", "clk"), ([], "consume", "clk"), (["q"], "move", "clk")]
#guard fifoPipe2.design.size == 10

-- Two action calls on the FIFO: legal syntax.
#guard fjfjViolation.enq_deq.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 1), (0, 0)]
#guard fjfjViolation.design.regs.map (·.1) == [["q", "valid"], ["q", "data"]]

/-! ## Clocks and I/O -/

#guard twoClocks.design.rules ==
  [([], "countA", "clkA"), ([], "sync1", "clkB"), ([], "sync2", "clkB")]
#guard twoClocks.design.regs.map (fun (p, r) => (p, r.clock, r.reset)) ==
  [(["a"], "clkA", some "rstA"), (["s1"], "clkB", some "rstB"), (["s2"], "clkB", some "rstB")]
#guard ruleOrder (twoClocks.body.schedule "clkA") == [0]
#guard ruleOrder (twoClocks.body.schedule "clkB") == [2, 1]
#guard (twoClocks.body.schedule "clk").isEmpty
#guard twoClocks.design.resets.map (·.kind) == [.sync, .async]
-- `sync1` reads `a` (on `clkA`) from `clkB`.
#guard twoClocks.sync1.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]

#guard io.design.iface.values.map (·.name) == ["get"]
#guard io.design.iface.actions.map (·.name) == ["put"]
#guard (io.body.schedule "clk").length == 3
#guard ruleOrder (io.body.schedule "clk") == [0]
-- `put`, then `get`, then `bump`: the output reads through port 1 what
-- `put` wrote, before `bump`'s port-1 write.
#guard (io.body.schedule "clk").map (fun
    | .action _ => "action" | .value _ => "value" | .rule _ => "rule" | .inst _ => "inst") ==
  ["action", "value", "rule"]
#guard (io.body.actions ⟨0, by decide⟩).actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard (io.body.values ⟨0, by decide⟩).valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]

/-! ## Memories -/

-- `acc.rd0`, `idx.rd0`, then the read of `rf` at that address, then
-- `idx.rd0` again; writes of `acc` and `idx`.
#guard memSum.step.body.valueCalls.map (fun (i, m) => (i.val, m)) ==
  [(2, 0), (1, 0), (0, 0), (1, 0)]
#guard memSum.step.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(2, 0), (1, 0)]
-- The initial contents are `3 · a`.
#guard (List.range 4).map (fun a => (memSum.rf.init (BitVec.ofNat 2 a)).toNat) == [0, 3, 6, 9]

-- `writer` reads `x` and writes `rf` through port 0; the readers read `rf`
-- through port 1 and write `y` and `z`.
#guard memFwd.writer.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(1, 0)]
#guard memFwd.writer.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard memFwd.readSame.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]
#guard memFwd.readOther.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(3, 0)]
#guard ruleOrder (memFwd.body.schedule "clk") == [0, 1, 2]
#guard memConflict.first.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard memConflict.second.body.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]

#guard memFwd.design.mems.map (·.1) == [["rf"]]
#guard memFwd.design.regs.map (·.1) == [["x"], ["y"], ["z"]]
#guard memFwd.design.size == 5
#guard memSum.design.mems.map (fun (p, m) => (p, m.addr, m.data, m.clock)) ==
  [(["rf"], 2, 8, "clk")]

-- `memWr` builds the concatenation of the address and the data.
example : memConflict.first.body =
    .callAction ⟨0, by decide⟩ ⟨0, by decide⟩ (.binop .concat (.const 0#2) (.const 0x11#8)) := rfl

/-! ## Resets read as values -/

-- `resetLevels` reads its resets through levels of its own, one of them in
-- `q`, which `rsts` lists with their paths, resets and clocks.
#guard resetLevels.design.rsts ==
  [(["q", "rst"], "rst", "clk"), (["rst"], "rst", "clk"), (["arst"], "arst", "clk")]
#guard resetLevels.record.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(5, 0), (6, 0)]
#guard resetLevels.hold.body.valueCalls.map (fun (i, m) => (i.val, m)) == [(6, 0)]
#guard resetLevels.design.regs.map (·.1) == [["count"], ["inReset"], ["inAsync"], ["held"]]
#guard resetLevels.design.size == 9

/-! ## Children by position -/

example : pipeline.module = .node pipeline.body (Children.get
    (.cons "clock" (.reg pipeline.clock) (.cons "input" (.reg pipeline.input)
      (.cons "r" (.reg pipeline.r) (.cons "empty" (.reg pipeline.empty)
        (.cons "out" (.reg pipeline.out)
          (.cons "input_stream" (.extern "input_stream" byteFunction [])
            (.cons "f1" (.extern "f1" byteFunction [])
              (.cons "f2" (.extern "f2" byteFunction []) .nil))))))))) := rfl

/-- The children of `fifoPipe`, as its module lists them. -/
def fifoPipeChildren : Children fifoPipe.scope :=
  .cons "q" fifo1.module (.cons "counter" (.reg fifoPipe.counter)
    (.cons "sink" (.reg fifoPipe.sink) .nil))

example : fifoPipeChildren.get ⟨0, by decide⟩ = fifo1.module := rfl
example : fifoPipeChildren.get ⟨1, by decide⟩ = .reg fifoPipe.counter := rfl
example : fifoPipeChildren.get ⟨2, by decide⟩ = .reg fifoPipe.sink := rfl

/-! ## Every design -/

/-- The designs, for checks that apply to all of them. -/
def designs : List Design :=
  [increment.design, swap.design, aborts.design, conditionalAbort.design, collatz.design,
   collatzEhr.design, fwd.design, blocked.design, parallel.design, oraat.design,
   pipeline.design, fifoPipe.design, fifoPipe2.design, fjfjViolation.design, twoClocks.design,
   io.design, memSum.design, memFwd.design, memConflict.design, dma.design,
   clockDomains.design, resetDomains.design, resetLevels.design]

#guard designs.map (·.name) ==
  ["increment", "swap", "aborts", "conditionalAbort", "collatz", "collatzEhr", "fwd",
   "blocked", "parallel", "oraat", "pipeline", "fifoPipe", "fifoPipe2", "fjfjViolation",
   "twoClocks", "io", "memSum", "memFwd", "memConflict", "dma", "clockDomains", "resetDomains",
   "resetLevels"]
-- Every rule is on a declared clock, and every register and memory too.
#guard designs.all fun d => d.rules.all fun (_, _, c) => d.clocks.contains c
#guard designs.all fun d => d.regs.all fun (_, r) => d.clocks.contains r.clock
#guard designs.all fun d => d.mems.all fun (_, m) => d.clocks.contains m.clock
-- The registry has them all, in order.
#guard all.map (·.name) == designs.map (·.name)
