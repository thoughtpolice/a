-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Concrete.Pretty
public import Tuna.Examples
-- Lets `#guard` print the examples while this module elaborates.
meta import Tuna.Concrete.Pretty
meta import Tuna.Examples

/-!
# The concrete syntax

Example designs printed whole, compared with the text they should read
as: the layout is part of what is tested, and these goldens are also the
place to judge it. Then the parts on their own: statements and their
layout, the parentheses of operators, names that would hide others, the
wrapping of long lines, values, interfaces, and the reports of a tick.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

/-! ## Designs -/

-- Kôika §2.3, as the paper writes it, with the helpers `iseven` and
-- `isodd` inlined and the port of every call explicit.
#guard collatzEhr.design.toString == r#"design collatzEhr
module top @(clk) : {}
  reg r : bits 8 @clk = 0x07#8
  rule divide @clk =
    let v = r.rd0 in
    if slice[0,1](v) == 0x0#1 then r.wr0(v >> 0x01#8)
  rule multiply @clk =
    let v = r.rd1 in
    if slice[0,1](v) == 0x1#1 then r.wr1(0x03#8 * v + 0x01#8)
  schedule clk = [divide; multiply]"#

-- A module with methods under rules that call them: the instances in the
-- order of the scope, the sub-module first, then rules and the schedule.
-- The FIFO's interface does not fit on its line, so it has one method per
-- line, indented below it.
#guard fifoPipe.design.toString == r#"design fifoPipe
module top @(clk) : {}
  inst q =
    module q @(clk) : {
        value first : unit -> bits 8 @clk;
        value canEnq : unit -> bits 1 @clk;
        value canDeq : unit -> bits 1 @clk;
        action deq : unit @clk;
        action enq : bits 8 @clk } @(clk)
      reg valid : bits 1 @clk = 0x0#1
      reg data : bits 8 @clk = 0x00#8
      method first(arg) =
        if valid.rd0 then data.rd0 else abort
      method canEnq(arg) =
        not(valid.rd1)
      method canDeq(arg) =
        valid.rd0
      method deq(arg) =
        if valid.rd0 then valid.wr0(0x0#1) else abort
      method enq(arg) =
        if valid.rd1 then abort
        else
          data.wr0(arg);
          valid.wr1(0x1#1)
  reg counter : bits 8 @clk = 0x00#8
  reg sink : bits 8 @clk = 0x00#8
  rule produce @clk =
    q.enq(counter.rd0);
    counter.wr0(counter.rd0 + 0x01#8)
  rule consume @clk =
    sink.wr0(q.first);
    q.deq()
  schedule clk = [consume; produce; inst q]"#

-- Clocks, resets and a schedule per clock.
#guard twoClocks.design.toString == r#"design twoClocks
module top @(clkA, clkB, rstA : sync @clkA, rstB : async @clkB) : {}
  reg a : bits 8 @clkA = 0x00#8 reset rstA
  reg s1 : bits 8 @clkB = 0x00#8 reset rstB
  reg s2 : bits 8 @clkB = 0x00#8 reset rstB
  rule countA @clkA =
    a.wr0(a.rd0 + 0x01#8)
  rule sync1 @clkB =
    s1.wr0(a.rd0)
  rule sync2 @clkB =
    s2.wr0(s1.rd0)
  schedule clkA = [countA]
  schedule clkB = [sync2; sync1]"#

-- The design's I/O is its top module's interface, and the schedule says
-- where the environment calls it.
#guard io.design.toString == r#"design io
module top @(clk) : {
    value get : unit -> bits 8 @clk;
    action put : bits 8 @clk }
  reg v : bits 8 @clk = 0x00#8
  rule bump @clk =
    v.wr1(v.rd1 + 0x01#8)
  method get(arg) =
    v.rd1
  method put(arg) =
    v.wr0(arg)
  schedule clk = [action put; value get; bump]"#

-- The paper's pipeline: a branch that is a sequence is a block under its
-- `then` or `else`, and externs are one line each.
#guard (pipeline.module.pretty "top").pretty 80 == r#"module top @(clk) : {}
  reg clock : bits 8 @clk = 0x00#8
  reg input : bits 8 @clk = 0x00#8
  reg r : bits 8 @clk = 0x00#8
  reg empty : bits 1 @clk = 0x1#1
  reg out : bits 8 @clk = 0x00#8
  extern input_stream : { value apply : bits 8 -> bits 8 @clk } @(clk)
  extern f1 : { value apply : bits 8 -> bits 8 @clk } @(clk)
  extern f2 : { value apply : bits 8 -> bits 8 @clk } @(clk)
  rule feed_pipeline @clk =
    clock.wr0(clock.rd0 + 0x01#8);
    input.wr0(input_stream.apply(clock.rd0))
  rule do_f2 @clk =
    if empty.rd0 then abort
    else
      out.wr0(f2.apply(r.rd0));
      empty.wr0(0x1#1)
  rule do_f1 @clk =
    if empty.rd1 then
      empty.wr1(0x0#1);
      r.wr0(f1.apply(input.rd1))
    else abort
  schedule clk = [feed_pipeline; do_f2; do_f1]"#

-- A memory is declared with its address type in brackets and its initial
-- contents, entry by entry when they differ; a read takes the address, and
-- a write the address and the entry as two arguments.
#guard memFwd.design.toString == r#"design memFwd
module top @(clk) : {}
  mem rf : [bits 2] bits 8 @clk = [0xa0#8, 0xa1#8, 0xa2#8, 0xa3#8]
  reg x : bits 8 @clk = 0x2a#8
  reg y : bits 8 @clk = 0x00#8
  reg z : bits 8 @clk = 0x00#8
  rule writer @clk =
    rf.wr0(0x0#2, x.rd0)
  rule readSame @clk =
    y.wr0(rf.rd1(0x0#2))
  rule readOther @clk =
    z.wr0(rf.rd1(0x1#2))
  schedule clk = [writer; readSame; readOther]"#

#guard memSum.design.toString == r#"design memSum
module top @(clk) : {}
  mem rf : [bits 2] bits 8 @clk = [0x00#8, 0x03#8, 0x06#8, 0x09#8]
  reg idx : bits 2 @clk = 0x0#2
  reg acc : bits 8 @clk = 0x00#8
  rule step @clk =
    acc.wr0(acc.rd0 + rf.rd0(idx.rd0));
    idx.wr0(idx.rd0 + 0x1#2)
  schedule clk = [step]"#

-- Resets read as values: every level of a reset a module reads is
-- declared, `reset rst = rst`, the sub-module's of its own port; the reads
-- are `rst.asserted`.
#guard resetLevels.design.toString == r#"design resetLevels
module top @(clk, slow, rst : sync @clk, arst : async @clk) : {
    value levels : unit -> bits 2 @clk }
  reg count : bits 8 @clk = 0x00#8 reset rst
  reg inReset : bits 1 @clk = 0x0#1
  reg inAsync : bits 1 @clk = 0x0#1
  reg held : bits 1 @slow = 0x0#1
  inst q =
    module q @(clk, rst : sync @clk) : {
        value busy : unit -> bits 1 @clk } @(clk, rst)
      reset rst = rst
      method busy(arg) =
        rst.asserted
  reset rst = rst
  reset arst = arst
  rule tally @clk =
    count.wr0(count.rd0 + 0x01#8)
  rule record @clk =
    inReset.wr0(rst.asserted);
    inAsync.wr0(arst.asserted)
  rule hold @slow =
    held.wr0(arst.asserted)
  method levels(arg) =
    q.busy ++ arst.asserted
  schedule clk = [value levels; tally; record]
  schedule slow = [hold]"#
-- A level alone is one line, its declaration; it names its clock.
#guard toString ((Module.rst "rst" "clk").pretty "q.rst") == "reset q.rst = rst"

-- A module prints the schedules of its clock ports, its ports first. A
-- register, an extern or a memory alone is one line.
#guard ((toString (twoClocks.module.pretty "top")).splitOn "\n").filter (·.startsWith "  schedule") ==
  ["  schedule clkA = [countA]", "  schedule clkB = [sync2; sync1]"]
#guard ((toString (twoClocks.module.pretty "top")).splitOn "\n").head? ==
  some "module top @(clkA, clkB, rstA : sync @clkA, rstB : async @clkB) : {}"
#guard toString ((Module.reg twoClocks.a).pretty "a") ==
  "reg a : bits 8 @clkA = 0x00#8 reset rstA"
#guard toString ((Module.extern "ram" byteFunction []).pretty "mem") ==
  "extern mem = ram : { value apply : bits 8 -> bits 8 @clk } @(clk)"
#guard toString ((Module.mem (.mk' 10 32 0 (clock := "fast"))).pretty "big") ==
  "mem big : [bits 10] bits 32 @fast = 0x00000000#32"
-- Long contents are laid out in runs of a number of items.
#guard chunks 3 [1, 2, 3, 4, 5, 6, 7] == [[1, 2, 3], [4, 5, 6], [7]]
#guard chunks 2 [1, 2, 3, 4] == [[1, 2], [3, 4]] && chunks 8 ([] : List Nat) == []

/-! ## Actions -/

/-- A register, a byte function, and a register of unit for `skip`. -/
def scope : Scope :=
  [("r", (Reg.mk' (.bits 8) 0).iface), ("f", byteFunction), ("t", (Reg.mk' .unit 0).iface)]

/-- The action printed at 80 columns. -/
def show80 {Γ : Ctx} {τ : Ty} (a : Action scope Γ τ) : String := a.pretty.pretty 80

-- `let` breaks after `in`; an `if` whose branches are expressions is on one
-- line if it fits, and otherwise `else` starts the next; an operation
-- inside another of a higher precedence is in parentheses; `sel` is
-- indexing and unary operators are functions with their parameters in
-- brackets.
#guard show80
    (.let_ "x" (.rd .p0 0)
      (.ite (.binop .ult (.var .here) (.const 0x10))
        (.wr .p0 0 (.binop .mul (.binop .add (.var .here) (.const 1)) (.call 1 0 (.var .here))))
        (.wr .p1 0 (.unop (.zext 8) (.binop .sel (.var .here) (.const 7#3)))))
      : Action scope [] .unit) == r#"let x = r.rd0 in
if x <u 0x10#8 then r.wr0((x + 0x01#8) * f.apply(x))
else r.wr1(zext[8](x[0x7#3]))"#

-- Every unary operator, and infix operators nested both ways: `^` inside
-- `++` binds looser and has parentheses, `>>>` binds tighter and has none.
-- The line is too long, so it breaks after the outermost operator.
#guard show80
    (.binop .concat
      (.binop .xor (.unop .not (.rd .p0 0)) (.unop (.sext 8) (.unop (.slice 4 4) (.rd .p0 0))))
      (.binop .ashr (.unop (.repeat 2) (.unop (.slice 0 4) (.rd .p0 0))) (.const 1#2))
      : Action scope [] (.bits 16)) == r#"(not(r.rd0) ^ sext[8](slice[4,4](r.rd0))) ++
  repeat[2](slice[0,4](r.rd0)) >>> 0x1#2"#

-- A binder that would hide a variable of the same name gets a suffix, so
-- the inner `x` and the outer one stay apart.
#guard show80
    (.let_ "x" (.rd .p0 0)
      (.let_ "x" (.binop .add (.var .here) (.const 1))
        (.binop .sub (.var .here) (.var (.there .here))))
      : Action scope [] (.bits 8)) == r#"let x = r.rd0 in
let x_1 = x + 0x01#8 in
x_1 - x"#

-- An action call whose argument is a concatenation prints it as two
-- arguments, the first the high bits, whatever the instance; a value call's
-- argument, or a concatenation inside an argument, prints as it is.
#guard show80 (.wr .p0 0 (.binop .concat (.const 1#4) (.unop (.slice 0 4) (.rd .p0 0)))
    : Action scope [] .unit) == "r.wr0(0x1#4, slice[0,4](r.rd0))"
#guard show80 (.wr .p0 0 (.binop .concat (.binop .concat (.const 1#2) (.const 2#2)) (.const 3#4))
    : Action scope [] .unit) == "r.wr0(0x1#2 ++ 0x2#2, 0x3#4)"
#guard show80 (.call 1 0 (.binop .concat (.const 1#4) (.const 2#4)) : Action scope [] (.bits 8)) ==
  "f.apply(0x1#4 ++ 0x2#4)"

-- In a method body, `arg` is the context's variable.
#guard show80 (.wr .p0 0 (.var .here) : Action scope [("arg", .bits 8)] .unit) == "r.wr0(arg)"

-- An `else` that is `skip` is left out, an `else` that is an `if` makes a
-- chain, and a branch that is a statement is a block.
#guard show80
    (.ite (.binop .eq (.rd .p0 0) (.const 0))
      (.seq (.wr .p0 0 (.const 1)) (.act 2 0 .skip))
      (.ite (.binop .eq (.rd .p0 0) (.const 1)) (.wr .p0 0 (.const 2)) .skip)
      : Action scope [] .unit) == r#"if r.rd0 == 0x00#8 then
  r.wr0(0x01#8);
  t.wr0()
else if r.rd0 == 0x01#8 then r.wr0(0x02#8)"#

-- A statement where an expression is expected is in parentheses, and a
-- unit argument that is not `skip` is printed.
#guard show80
    (.wr .p0 0
      (.binop .add (.ite (.binop .sel (.rd .p0 0) (.const 0#3)) (.const 1) (.const 2))
        (.call 1 0 (.const 3)))
      : Action scope [] .unit) ==
  "r.wr0((if r.rd0[0x0#3] then 0x01#8 else 0x02#8) + f.apply(0x03#8))"
#guard show80 (.callValue ⟨0, by decide⟩ ⟨0, by decide⟩ .abort : Action scope [] (.bits 8)) ==
  "r.rd0(abort)"

-- Lines longer than the width break: an `if` puts its `then` branch on a
-- line of its own and `else` on the next, and an operation breaks after
-- its operator.
#guard (Action.pretty
    (.ite (.binop .ult (.rd .p0 0) (.const 0x10))
      (.wr .p0 0 (.binop .add (.call 1 0 (.rd .p0 0)) (.call 1 0 (.const 7))))
      .abort
      : Action scope [] .unit)).pretty 30 == r#"if r.rd0 <u 0x10#8 then
  r.wr0(f.apply(r.rd0) +
      f.apply(0x07#8))
else abort"#

/-! ## Values and interfaces -/

#guard toString (Ty.pretty (.bits 8)) == "bits 8"
#guard toString (Ty.pretty .unit) == "unit"
#guard toString (Ty.prettyValue (.bits 8) 0x2A) == "0x2a#8"
#guard toString (Ty.prettyValue (.bits 1) 1) == "0x1#1"
#guard toString (Ty.prettyValue .unit 0) == "tt"
#guard toString (Action.pretty (.const 0 : Action scope [] .unit)) == "skip"
#guard toString Interface.empty.pretty == "{}"
#guard fifo1.iface.pretty.pretty 200 ==
  "{ value first : unit -> bits 8 @clk; value canEnq : unit -> bits 1 @clk; " ++
    "value canDeq : unit -> bits 1 @clk; action deq : unit @clk; action enq : bits 8 @clk }"

/-! ## Reports -/

-- The first tick of the pipeline: `do_f2` finds the queue empty.
#guard toString (pipeline.design.tick .fjfj pipeline.oracle "clk" (.silent _)
    (pipeline.design.init pipeline.oracle)).2.fired.format ==
  "fired: feed_pipeline, do_f1\nfailed: do_f2 (abort)"

-- The first tick of `fifoPipe`: `consume` fails inside the FIFO's `first`.
#guard toString (fifoPipe.design.tick .fjfj .empty "clk" (.silent _)
    (fifoPipe.design.init .empty)).2.fired.format ==
  "fired: produce\nfailed: consume (in q.first: abort)"

-- A tick in which every rule fires is one line; one in which none does
-- says so.
#guard toString (Fired.format ⟨["divide", "multiply"], []⟩) == "fired: divide, multiply"
#guard toString (Fired.format ⟨[], [("a", .write0Conflict "r"), ("b", .read1AfterWrite1 "r")]⟩) ==
  "fired: nothing\nfailed: a (r.wr0 after a write or an rd1 in the cycle), " ++
    "b (r.rd1 after a wr1 earlier in the cycle)"

-- What the environment of `io` reads: `get` sees the bumped value only in
-- the next cycle.
#guard (io.design.tick .fjfj .empty "clk" (.silent _) (io.design.init .empty)).2.out.format.map
    toString == ["get = 0x00#8"]

#guard toString (Failure.inMethod "q" "enq" (.inMethod "valid" "wr1" .abort)).format ==
  "in q.enq: in valid.wr1: abort"
#guard toString (Failure.externActionTwice "acc" "add").format ==
  "acc.add called twice in the cycle"
#guard toString (Failure.externValueAfterAction "x" "peek").format ==
  "x.peek after an action call earlier in the cycle"
#guard toString (Failure.externActionOrder "x" "add" "double").format ==
  "x.add after x.double in the cycle"
#guard toString (Failure.repeatedActionCall "q").format == "a second action call on q"
#guard toString (Failure.noSuchRule "nope").format == "no rule named nope"

#guard [Mode.fjfj, .strict].all fun m => Mode.ofString? m.name == some m
#guard Mode.ofString? "fast" == none
-- Kôika's intra-rule forwarding is not a mode.
#guard Mode.ofString? "koika" == none
