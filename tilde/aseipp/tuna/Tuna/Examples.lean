-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Externs

/-!
# Example designs

The programs of the Kôika paper (Bourgeat et al., *The Essence of
Bluespec*, PLDI 2020), transcribed as they are written there, and a few
more for what the paper does not show: a module with methods (Fjfj),
several clocks and resets, a design with inputs and outputs, memories,
designs that use the library's externs (`Tuna.Externs`), and externs on
two clocks with the resets of each.

Each example lives in its own namespace with its registers, scope, rules,
body, module and design as separate definitions, so tests and later steps
can reach any part. Instances are referred to by their position in the
scope, which each `scope` lists in order. Where the paper gives no width
a register has 8 bits; a bitstring literal such as `0b10` has as many
bits as it has digits, as in the paper's syntax (its §3.1). `rd` and `wr`
without a port are `rd0` and `wr0` (its §2.3). Every design has one clock,
`"clk"`, unless it says otherwise.

`Examples.all` lists every design with the oracle it runs under, by name,
for the tests and the `tuna` program: the library's (`Externs.oracle`),
after the example's own externs if it has any (`Externs.oracleWith`).
-/

@[expose] public section

namespace Tuna.Examples

/-! ## Combinational helpers

The paper treats these as named combinational functions; here they are
written with the primitive operators, which is what a front end would
inline them to. -/

/-- The paper's `inc`: add one, modulo the width. -/
def inc {S : Scope} {Γ : Ctx} {n : Nat} (a : Action S Γ (.bits n)) : Action S Γ (.bits n) :=
  .binop .add a (.const 1)

/-- The paper's `iseven` and `even`: bit 0 is clear. -/
def isEven {S : Scope} {Γ : Ctx} {n : Nat} (a : Action S Γ (.bits n)) : Action S Γ .bool :=
  .binop .eq (.unop (.slice 0 1) a) (.const 0)

/-- The paper's `isodd`: bit 0 is set. -/
def isOdd {S : Scope} {Γ : Ctx} {n : Nat} (a : Action S Γ (.bits n)) : Action S Γ .bool :=
  .binop .eq (.unop (.slice 0 1) a) (.const 1)

/-- The one method of a function on bytes, `apply`, on `clk`. -/
abbrev byteApply : ValueSig := ⟨"apply", .bits 8, .bits 8, "clk"⟩

/-- The interface of an external combinational function on bytes: one
value method, `apply`, and no state to change. -/
def byteFunction : Interface where
  clocks := ["clk"]
  resets := []
  values := [byteApply]
  actions := []

/-! ## `increment` (Kôika §2.1) -/

namespace increment

/-- The register the rule increments. -/
def r : Reg := .mk' (.bits 8) 0

/-- `r`. -/
def scope : Scope := [("r", r.iface)]

/-- `rule increment = let v = r.rd in r.wr(inc(v))` -/
def increment : Rule scope where
  name := "increment"
  clock := "clk"
  body := .let_ "v" (.rd .p0 0) (.wr .p0 0 (inc (.var .here)))

/-- The one rule, alone in the schedule. -/
def body : Body scope := .noMethods [increment] (Body.singleClock "clk" [.ruleAt 0])

/-- The rule over its register. -/
def module : Module (.onClocks ["clk"]) := .node' body (.cons "r" (.reg r) .nil)

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "increment"
  iface := .onClocks ["clk"]
  top := module

end increment

/-! ## `swap` (Kôika §2.1) -/

namespace swap

/-- One of the two registers swapped. -/
def r : Reg := .mk' (.bits 8) 0

/-- The other register swapped. -/
def s : Reg := .mk' (.bits 8) 1

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule swap = s.wr(r.rd); r.wr(s.rd)`. Both reads see the values the
cycle started with, so no temporary is needed. -/
def swap : Rule scope where
  name := "swap"
  clock := "clk"
  body := .seq (.wr .p0 1 (.rd .p0 0)) (.wr .p0 0 (.rd .p0 1))

/-- The one rule, alone in the schedule. -/
def body : Body scope := .noMethods [swap] (Body.singleClock "clk" [.ruleAt 0])

/-- The rule over its registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "swap"
  iface := .onClocks ["clk"]
  top := module

end swap

/-! ## `aborts` (Kôika §2.1) -/

namespace aborts

/-- A register written once. -/
def r : Reg := .mk' (.bits 2) 0

/-- A register written twice. -/
def s : Reg := .mk' (.bits 2) 0

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule aborts = r.wr(0b11); s.wr(0b00); s.wr(0b01)`. The second write
to `s` aborts the rule, so not even the write to `r` happens. -/
def aborts : Rule scope where
  name := "aborts"
  clock := "clk"
  body :=
    .seq (.wr .p0 0 (.const 0b11#2))
      (.seq (.wr .p0 1 (.const 0b00#2)) (.wr .p0 1 (.const 0b01#2)))

/-- The one rule, alone in the schedule. -/
def body : Body scope := .noMethods [aborts] (Body.singleClock "clk" [.ruleAt 0])

/-- The rule over its registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "aborts"
  iface := .onClocks ["clk"]
  top := module

end aborts

/-! ## `conditionalAbort` (Kôika §2.1) -/

namespace conditionalAbort

/-- The first register tested. -/
def r : Reg := .mk' (.bits 8) 0

/-- The second register tested. -/
def s : Reg := .mk' (.bits 8) 1

/-- The register written when a test succeeds. -/
def t : Reg := .mk' (.bits 1) 0

/-- `r`, `s`, `t`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface), ("t", t.iface)]

/-- `rule conditional_abort = if r.rd == 0 then t.wr(0b1); if s.rd == 0 then t.wr(0b1)`.
It writes `t` twice, and so aborts, exactly when `r` and `s` both hold 0. -/
def conditional_abort : Rule scope where
  name := "conditional_abort"
  clock := "clk"
  body :=
    .seq (.ifThen (.binop .eq (.rd .p0 0) (.const 0)) (.wr .p0 2 (.const 0b1#1)))
      (.ifThen (.binop .eq (.rd .p0 1) (.const 0)) (.wr .p0 2 (.const 0b1#1)))

/-- The one rule, alone in the schedule. -/
def body : Body scope := .noMethods [conditional_abort] (Body.singleClock "clk" [.ruleAt 0])

/-- The rule over its registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg r) (.cons "s" (.reg s) (.cons "t" (.reg t) .nil)))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "conditionalAbort"
  iface := .onClocks ["clk"]
  top := module

end conditionalAbort

/-! ## `collatz` (Kôika §2.1) -/

namespace collatz

/-- The current term of the sequence. The paper gives no initial value; 7
reaches 52 before it falls to the 4, 2, 1 cycle, so it fits in 8 bits. -/
def r : Reg := .mk' (.bits 8) 7

/-- `r`. -/
def scope : Scope := [("r", r.iface)]

/-- `rule divide = let v = r.rd in if iseven(v) then r.wr(v >> 1)` -/
def divide : Rule scope where
  name := "divide"
  clock := "clk"
  body :=
    .let_ "v" (.rd .p0 0)
      (.ifThen (isEven (.var .here)) (.wr .p0 0 (.binop .lshr (.var .here) (.const 1#8))))

/-- `rule multiply = let v = r.rd in if isodd(v) then r.wr(3 * v + 1)` -/
def multiply : Rule scope where
  name := "multiply"
  clock := "clk"
  body :=
    .let_ "v" (.rd .p0 0)
      (.ifThen (isOdd (.var .here))
        (.wr .p0 0 (.binop .add (.binop .mul (.const 3) (.var .here)) (.const 1))))

/-- `schedule collatz = [divide; multiply]` (the paper's §2.3 gives the
schedule). With port 0 only, the two rules never fire in the same cycle. -/
def body : Body scope :=
  .noMethods [divide, multiply] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over their register. -/
def module : Module (.onClocks ["clk"]) := .node' body (.cons "r" (.reg r) .nil)

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "collatz"
  iface := .onClocks ["clk"]
  top := module

end collatz

/-! ## `collatzEhr` (Kôika §2.3) -/

namespace collatzEhr

/-- The current term of the sequence, starting at 7 as in `collatz`. -/
def r : Reg := .mk' (.bits 8) 7

/-- `r`. -/
def scope : Scope := [("r", r.iface)]

/-- `rule divide = let v = r.rd0 in if iseven(v) then r.wr0(v >> 1)` -/
def divide : Rule scope where
  name := "divide"
  clock := "clk"
  body :=
    .let_ "v" (.rd .p0 0)
      (.ifThen (isEven (.var .here)) (.wr .p0 0 (.binop .lshr (.var .here) (.const 1#8))))

/-- `rule multiply = let v = r.rd1 in if isodd(v) then r.wr1(3 * v + 1)`.
Port 1 sees what `divide` wrote, so both rules can fire in one cycle. -/
def multiply : Rule scope where
  name := "multiply"
  clock := "clk"
  body :=
    .let_ "v" (.rd .p1 0)
      (.ifThen (isOdd (.var .here))
        (.wr .p1 0 (.binop .add (.binop .mul (.const 3) (.var .here)) (.const 1))))

/-- `schedule collatz = [divide; multiply]` -/
def body : Body scope :=
  .noMethods [divide, multiply] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over their register. -/
def module : Module (.onClocks ["clk"]) := .node' body (.cons "r" (.reg r) .nil)

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "collatzEhr"
  iface := .onClocks ["clk"]
  top := module

end collatzEhr

/-! ## `fwd` (Kôika §2.3) -/

namespace fwd

/-- The counter `inc_r` advances. -/
def r : Reg := .mk' (.bits 3) 0

/-- Where `check_r` copies even values of `r`. -/
def s : Reg := .mk' (.bits 3) 0

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule inc_r = let v = r.rd0 in if v < 0b101 then r.wr0(inc(v))` -/
def inc_r : Rule scope where
  name := "inc_r"
  clock := "clk"
  body :=
    .let_ "v" (.rd .p0 0)
      (.ifThen (.binop .ult (.var .here) (.const 0b101#3)) (.wr .p0 0 (inc (.var .here))))

/-- `rule check_r = let v = r.rd1 in if even(v) then s.wr0(v)`. Port 1
sees the value `inc_r` wrote earlier in the cycle: it is forwarded. -/
def check_r : Rule scope where
  name := "check_r"
  clock := "clk"
  body := .let_ "v" (.rd .p1 0) (.ifThen (isEven (.var .here)) (.wr .p0 1 (.var .here)))

/-- `schedule fwd = [inc_r; check_r]` -/
def body : Body scope :=
  .noMethods [inc_r, check_r] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over their registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "fwd"
  iface := .onClocks ["clk"]
  top := module

end fwd

/-! ## `blocked` and `parallel` (Kôika §2.2)

Two schedules of the same two rules. `parallel` reuses the registers,
scope and rules of `blocked`. -/

namespace blocked

/-- The register `write_r` writes and `read_r` reads. Two bits, the width
of `0b10`. -/
def r : Reg := .mk' (.bits 2) 0

/-- The register `read_r` writes. -/
def s : Reg := .mk' (.bits 2) 0

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule write_r = r.wr(0b10)` -/
def write_r : Rule scope where
  name := "write_r"
  clock := "clk"
  body := .wr .p0 0 (.const 0b10#2)

/-- `rule read_r = s.wr(inc(r.rd))` -/
def read_r : Rule scope where
  name := "read_r"
  clock := "clk"
  body := .wr .p0 1 (inc (.rd .p0 0))

/-- `schedule blocked = [write_r; read_r]`. `read_r` reads `r` through
port 0 after `write_r` wrote it, so it never fires. -/
def body : Body scope :=
  .noMethods [write_r, read_r] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over their registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "blocked"
  iface := .onClocks ["clk"]
  top := module

end blocked

namespace parallel

open blocked in
/-- `schedule parallel = [read_r; write_r]`: both rules fire every cycle. -/
def body : Body blocked.scope :=
  .noMethods [write_r, read_r] (Body.singleClock "clk" [.ruleAt 1, .ruleAt 0])

/-- The rules over the registers of `blocked`. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "r" (.reg blocked.r) (.cons "s" (.reg blocked.s) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "parallel"
  iface := .onClocks ["clk"]
  top := module

end parallel

/-! ## `oraat` (Kôika §4) -/

namespace oraat

/-- Incremented, then decremented, in the same cycle. -/
def x : Reg := .mk' (.bits 8) 0

/-- Gets `x + 1`. -/
def y : Reg := .mk' (.bits 8) 0

/-- `x`, `y`. -/
def scope : Scope := [("x", x.iface), ("y", y.iface)]

/-- `rule incr = x.wr0(x.rd0 + 1)` -/
def incr : Rule scope where
  name := "incr"
  clock := "clk"
  body := .wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))

/-- `rule copy = y.wr0(x.rd1)` -/
def copy : Rule scope where
  name := "copy"
  clock := "clk"
  body := .wr .p0 1 (.rd .p1 0)

/-- `rule decr = x.wr1(x.rd1 - 1)` -/
def decr : Rule scope where
  name := "decr"
  clock := "clk"
  body := .wr .p1 0 (.binop .sub (.rd .p1 0) (.const 1))

/-- `schedule _ = [incr; copy; decr]`. All three fire every cycle, which
leaves `x` as it was and `y` at `x + 1`, as running them one at a time
would. -/
def body : Body scope :=
  .noMethods [incr, copy, decr] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2])

/-- The rules over their registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "x" (.reg x) (.cons "y" (.reg y) .nil))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "oraat"
  iface := .onClocks ["clk"]
  top := module

end oraat

/-! ## `pipeline` (Kôika §5) -/

namespace pipeline

/-- Counts cycles; the position in the input stream. -/
def clock : Reg := .mk' (.bits 8) 0

/-- The latest value of the input stream. -/
def input : Reg := .mk' (.bits 8) 0

/-- The data of the one-element queue between `do_f1` and `do_f2`. -/
def r : Reg := .mk' (.bits 8) 0

/-- Whether the queue is empty; it starts so. -/
def empty : Reg := .mk' .bool 1

/-- The pipeline's result, `f2 (f1 x)`. -/
def out : Reg := .mk' (.bits 8) 0

/-- `clock`, `input`, `r`, `empty`, `out` (0 to 4), then the external
functions `input_stream`, `f1`, `f2` (5 to 7). -/
def scope : Scope :=
  [("clock", clock.iface), ("input", input.iface), ("r", r.iface), ("empty", empty.iface),
   ("out", out.iface), ("input_stream", byteFunction), ("f1", byteFunction),
   ("f2", byteFunction)]

/-- ```
rule feed_pipeline =
  clock.wr0(clock.rd0 + 1)
  input.wr0(input_stream(clock.rd0))
``` -/
def feed_pipeline : Rule scope where
  name := "feed_pipeline"
  clock := "clk"
  body :=
    .seq (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1)))
      (.wr .p0 1 (.call 5 0 (.rd .p0 0)))

/-- ```
rule do_f2 =
  if empty.rd0 then abort
  else
    // dequeue
    out.wr0(f2(r.rd0));
    empty.wr0(true)
``` -/
def do_f2 : Rule scope where
  name := "do_f2"
  clock := "clk"
  body :=
    .ite (.rd .p0 3) .abort
      (.seq (.wr .p0 4 (.call 7 0 (.rd .p0 2))) (.wr .p0 3 (.const 1#1)))

/-- ```
rule do_f1 =
  if empty.rd1 then
    // enqueue
    empty.wr1(false);
    r.wr0(f1(input.rd1))
  else abort
``` -/
def do_f1 : Rule scope where
  name := "do_f1"
  clock := "clk"
  body :=
    .ite (.rd .p1 3)
      (.seq (.wr .p1 3 (.const 0#1)) (.wr .p0 2 (.call 6 0 (.rd .p1 1))))
      .abort

/-- `schedule pipeline = [feed_pipeline; do_f2; do_f1]`. Once the queue
is full, `do_f2` and `do_f1` fire in the same cycle. -/
def body : Body scope :=
  .noMethods [feed_pipeline, do_f2, do_f1]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2])

/-- The rules over their registers and the three external functions. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body
    (.cons "clock" (.reg clock) (.cons "input" (.reg input) (.cons "r" (.reg r)
      (.cons "empty" (.reg empty) (.cons "out" (.reg out)
        (.cons "input_stream" (.extern "input_stream" byteFunction [])
          (.cons "f1" (.extern "f1" byteFunction [])
            (.cons "f2" (.extern "f2" byteFunction []) .nil))))))))

/-- A design with no inputs or outputs; the input stream is an extern. -/
def design : Design where
  name := "pipeline"
  iface := .onClocks ["clk"]
  top := module

/-- The pipeline's externs, which the paper leaves abstract: the input
stream is the identity on the cycle count, `f1` adds one and `f2` doubles.
So in cycle `n` (from 1) the stream gives `n - 1`, and after cycle
`k + 1`, `out` holds `2 · k`. They are the example's own, not the
library's: functions on bytes that only this design needs. -/
def table : List (String × (Σ I : Interface, Denot I)) :=
  [("input_stream", ⟨byteFunction, .ofFunction (sig := byteApply) id⟩),
   ("f1", ⟨byteFunction, .ofFunction (sig := byteApply) (· + 1)⟩),
   ("f2", ⟨byteFunction, .ofFunction (sig := byteApply) (· * 2)⟩)]

/-- The oracle of the pipeline's externs (`table`). -/
def oracle : Oracle := .ofList table

end pipeline

/-! ## `fifo1`: a module with methods

A one-element FIFO in the style of the queue of Kôika §5, as a module of
its own with Fjfj's value and action methods. `deq` and `first` use port
0 and `enq` uses port 1, so in a cycle that dequeues first, an enqueue can
still fire. -/

namespace fifo1

/-- Whether the FIFO holds an element; it starts empty. -/
def valid : Reg := .mk' .bool 0

/-- The element, when `valid` is set. -/
def data : Reg := .mk' (.bits 8) 0

/-- `valid`, `data`. -/
def scope : Scope := [("valid", valid.iface), ("data", data.iface)]

/-- Values `first`, `canEnq`, `canDeq`; actions `deq`, `enq`. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values :=
    [⟨"first", .unit, .bits 8, "clk"⟩, ⟨"canEnq", .unit, .bool, "clk"⟩,
     ⟨"canDeq", .unit, .bool, "clk"⟩]
  actions := [⟨"deq", .unit, "clk"⟩, ⟨"enq", .bits 8, "clk"⟩]

/-- `first() = if valid.rd0 then data.rd0 else abort` -/
def first : Action scope [("arg", .unit)] (.bits 8) := .ite (.rd .p0 0) (.rd .p0 1) .abort

/-- `canEnq() = !valid.rd1` -/
def canEnq : Action scope [("arg", .unit)] .bool := .unop .not (.rd .p1 0)

/-- `canDeq() = valid.rd0` -/
def canDeq : Action scope [("arg", .unit)] .bool := .rd .p0 0

/-- `deq() = if valid.rd0 then valid.wr0(0) else abort` -/
def deq : Action scope [("arg", .unit)] .unit := .ite (.rd .p0 0) (.wr .p0 0 (.const 0)) .abort

/-- `enq(arg) = if valid.rd1 then abort else (data.wr0(arg); valid.wr1(1))` -/
def enq : Action scope [("arg", .bits 8)] .unit :=
  .ite (.rd .p1 0) .abort (.seq (.wr .p0 1 (.var .here)) (.wr .p1 0 (.const 1)))

/-- The FIFO's methods, no rules, and so nothing to schedule. -/
def body : Body scope where
  iface := iface
  rules := []
  values := (ValueBodies.cons first (.cons canEnq (.cons canDeq .nil)) :
    ValueBodies scope iface.values).get
  actions := (ActionBodies.cons deq (.cons enq .nil) : ActionBodies scope iface.actions).get
  schedule := fun _ => []

/-- The FIFO over its registers. -/
def module : Module iface :=
  .node' body (.cons "valid" (.reg valid) (.cons "data" (.reg data) .nil))

end fifo1

/-! ## `fifoPipe`: rules calling a module's methods -/

namespace fifoPipe

/-- What `produce` enqueues next. -/
def counter : Reg := .mk' (.bits 8) 0

/-- What `consume` dequeued last. -/
def sink : Reg := .mk' (.bits 8) 0

/-- `q` (a `fifo1`), `counter`, `sink`. -/
def scope : Scope := [("q", fifo1.iface), ("counter", counter.iface), ("sink", sink.iface)]

/-- `rule produce = q.enq(counter.rd0); counter.wr0(counter.rd0 + 1)` -/
def produce : Rule scope where
  name := "produce"
  clock := "clk"
  body := .seq (.act 0 1 (.rd .p0 1)) (.wr .p0 1 (.binop .add (.rd .p0 1) (.const 1)))

/-- `rule consume = sink.wr0(q.first()); q.deq()` -/
def consume : Rule scope where
  name := "consume"
  clock := "clk"
  body := .seq (.wr .p0 2 (.call 0 0 .skip)) (.act 0 0 .skip)

/-- `[consume; produce]`, then the FIFO's own (empty) schedule. -/
def body : Body scope :=
  .noMethods [produce, consume] (Body.singleClock "clk" [.ruleAt 1, .ruleAt 0, .instAt 0])

/-- The rules over the FIFO and two registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body
    (.cons "q" fifo1.module (.cons "counter" (.reg counter) (.cons "sink" (.reg sink) .nil)))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "fifoPipe"
  iface := .onClocks ["clk"]
  top := module

end fifoPipe

/-! ## `fifo2`: two FIFOs in series, with a rule of its own

A two-element FIFO made of two `fifo1`s, `q1` and `q2`, and one rule,
`move`, which carries the head of `q1` into `q2`. It offers `fifo1`'s
interface: `enq` and `canEnq` are `q1`'s, `first`, `canDeq` and `deq`
`q2`'s. An element passes through `q1` on its way to `q2`, so `canDeq`
is false while it is in transit and `canEnq` is false while `q1` holds
it, whatever `q2` holds: the capacity is 2, but the readiness is not a
list's, which is why the FIFO's specification has to be relational
(Test/Refinement.lean). -/

namespace fifo2

/-- `q1`, `q2` (both `fifo1`). -/
def scope : Scope := [("q1", fifo1.iface), ("q2", fifo1.iface)]

/-- `rule move = q2.enq(q1.first()); q1.deq()` -/
def move : Rule scope where
  name := "move"
  clock := "clk"
  body := .seq (.act 1 1 (.call 0 0 .skip)) (.act 0 0 .skip)

/-- `first() = q2.first()` -/
def first : Action scope [("arg", .unit)] (.bits 8) := .call 1 0 .skip

/-- `canEnq() = q1.canEnq()` -/
def canEnq : Action scope [("arg", .unit)] .bool := .call 0 1 .skip

/-- `canDeq() = q2.canDeq()` -/
def canDeq : Action scope [("arg", .unit)] .bool := .call 1 2 .skip

/-- `deq() = q2.deq()` -/
def deq : Action scope [("arg", .unit)] .unit := .act 1 0 .skip

/-- `enq(arg) = q1.enq(arg)` -/
def enq : Action scope [("arg", .bits 8)] .unit := .act 0 1 (.var .here)

/-- `fifo1`'s methods over the two FIFOs, and `move`, then the FIFOs' own
(empty) schedules. -/
def body : Body scope where
  iface := fifo1.iface
  rules := [move]
  values := (ValueBodies.cons first (.cons canEnq (.cons canDeq .nil)) :
    ValueBodies scope fifo1.iface.values).get
  actions := (ActionBodies.cons deq (.cons enq .nil) : ActionBodies scope fifo1.iface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0, .instAt 0, .instAt 1]

/-- The body over any two FIFOs of its interface: `fifo1`s, or `fifo2`s
for a four-element FIFO. -/
def over (q1 q2 : Module fifo1.iface) : Module fifo1.iface :=
  .node' body (.cons "q1" q1 (.cons "q2" q2 .nil))

/-- Two `fifo1`s in series. -/
def module : Module fifo1.iface := over fifo1.module fifo1.module

end fifo2

/-! ## `fifoPipe2`: `fifoPipe` over the two-element FIFO -/

namespace fifoPipe2

/-- `fifoPipe`'s rules over a `fifo2` scheduled between them: `consume`
empties `q2`, `move` refills it from `q1` and `produce` refills `q1`, so
once primed all three fire every cycle and an element takes two cycles
to pass. -/
def body : Body fifoPipe.scope :=
  .noMethods [fifoPipe.produce, fifoPipe.consume]
    (Body.singleClock "clk" [.ruleAt 1, .instAt 0, .ruleAt 0])

/-- The rules over the two-element FIFO and `fifoPipe`'s registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body
    (.cons "q" fifo2.module
      (.cons "counter" (.reg fifoPipe.counter) (.cons "sink" (.reg fifoPipe.sink) .nil)))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "fifoPipe2"
  iface := .onClocks ["clk"]
  top := module

end fifoPipe2

/-! ## `fjfjViolation`: two action calls on one instance -/

namespace fjfjViolation

/-- `q` (a `fifo1`). -/
def scope : Scope := [("q", fifo1.iface)]

/-- `rule enq_deq = q.enq(1); q.deq()`. Well typed, but a rule may call at
most one action method of an instance (Fjfj), so it always aborts at the
call to `deq`. -/
def enq_deq : Rule scope where
  name := "enq_deq"
  clock := "clk"
  body := .seq (.act 0 1 (.const 1)) (.act 0 0 .skip)

/-- The rule, then the FIFO's own (empty) schedule. -/
def body : Body scope := .noMethods [enq_deq] (Body.singleClock "clk" [.ruleAt 0, .instAt 0])

/-- The rule over the FIFO. -/
def module : Module (.onClocks ["clk"]) := .node' body (.cons "q" fifo1.module .nil)

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "fjfjViolation"
  iface := .onClocks ["clk"]
  top := module

end fjfjViolation

/-! ## `twoClocks`: two clock domains and a synchronizer -/

namespace twoClocks

/-- A counter on `clkA`, reset by `rstA`. -/
def a : Reg := .mk' (.bits 8) 0 (clock := "clkA") (reset := some "rstA")

/-- The first stage of a two-register synchronizer on `clkB`. -/
def s1 : Reg := .mk' (.bits 8) 0 (clock := "clkB") (reset := some "rstB")

/-- The second stage of the synchronizer. -/
def s2 : Reg := .mk' (.bits 8) 0 (clock := "clkB") (reset := some "rstB")

/-- `a`, `s1`, `s2`. -/
def scope : Scope := [("a", a.iface), ("s1", s1.iface), ("s2", s2.iface)]

/-- `rule countA = a.wr0(a.rd0 + 1)`, on `clkA`. -/
def countA : Rule scope where
  name := "countA"
  clock := "clkA"
  body := .wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))

/-- `rule sync1 = s1.wr0(a.rd0)`, on `clkB`: reads a register of the other
domain, which is allowed for value methods. -/
def sync1 : Rule scope where
  name := "sync1"
  clock := "clkB"
  body := .wr .p0 1 (.rd .p0 0)

/-- `rule sync2 = s2.wr0(s1.rd0)`, on `clkB`. -/
def sync2 : Rule scope where
  name := "sync2"
  clock := "clkB"
  body := .wr .p0 2 (.rd .p0 1)

/-- The design's ports: the clocks `clkA` and `clkB`, a synchronous reset
on `clkA` and an asynchronous one on `clkB`. -/
def ports : Interface :=
  .onClocks ["clkA", "clkB"] [⟨"rstA", "clkA", .sync, .high⟩, ⟨"rstB", "clkB", .async, .high⟩]

/-- `[countA]` on `clkA`, `[sync2; sync1]` on `clkB`. The synchronizer
shifts its last stage first: `sync2` reads `s1` through port 0 before
`sync1` writes it, as a chain of flip-flops does. The other order would
abort `sync2` in every cycle in which `sync1` fires (Kôika's Read0, as in
`blocked`). -/
def body : Body scope :=
  .noMethodsOn ports.clocks ports.resets [countA, sync1, sync2]
    (Body.perClock [("clkA", [.ruleAt 0]), ("clkB", [.ruleAt 2, .ruleAt 1])])

/-- The rules over their registers. -/
def module : Module ports :=
  .node' body (.cons "a" (.reg a) (.cons "s1" (.reg s1) (.cons "s2" (.reg s2) .nil)))

/-- Two clocks, a synchronous reset on `clkA` and an asynchronous one on
`clkB`. -/
def design : Design where
  name := "twoClocks"
  iface := ports
  top := module

end twoClocks

/-! ## `io`: a design with an input and an output -/

namespace io

/-- The register the input writes and the output reads. -/
def v : Reg := .mk' (.bits 8) 0

/-- `v`. -/
def scope : Scope := [("v", v.iface)]

/-- The design's I/O: the output `get` and the input `put`. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"get", .unit, .bits 8, "clk"⟩]
  actions := [⟨"put", .bits 8, "clk"⟩]

/-- `get() = v.rd1`. The environment reads `get` after it may have called
`put` in the same cycle (see `body`), and `put` writes port 0. Under
Kôika's rules a port-0 read after a write in the same cycle aborts, while a
port-1 read after a port-0 write returns the value written: `get` returns
the value put this cycle, or the register's if there was none. -/
def get : Action scope [("arg", .unit)] (.bits 8) := .rd .p1 0

/-- `put(arg) = v.wr0(arg)` -/
def put : Action scope [("arg", .bits 8)] .unit := .wr .p0 0 (.var .here)

/-- `rule bump = v.wr1(v.rd1 + 1)`: adds one to what `put` wrote, if
anything, in the same cycle. -/
def bump : Rule scope where
  name := "bump"
  clock := "clk"
  body := .wr .p1 0 (.binop .add (.rd .p1 0) (.const 1))

/-- `[action put; value get; rule bump]`. `get` comes before `bump`: a
port-1 read after `bump`'s port-1 write would abort. -/
def body : Body scope where
  iface := iface
  rules := [bump]
  values := (ValueBodies.cons get .nil : ValueBodies scope iface.values).get
  actions := (ActionBodies.cons put .nil : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk" [.actionAt 0, .valueAt 0, .ruleAt 0]

/-- The methods and the rule over the register. -/
def module : Module iface := .node' body (.cons "v" (.reg v) .nil)

/-- A design whose top module's interface is its I/O. -/
def design : Design where
  name := "io"
  iface := iface
  top := module

end io

/-! ## `memSum`: reading a memory -/

namespace memSum

/-- Four bytes, the entry at address `a` holding `3 · a`. -/
def rf : Mem where
  addr := 2
  data := 8
  clock := "clk"
  init a := 3 * a.setWidth 8

/-- The address `step` reads next. -/
def idx : Reg := .mk' (.bits 2) 0

/-- The sum of the entries read so far. -/
def acc : Reg := .mk' (.bits 8) 0

/-- `rf`, `idx`, `acc`. -/
def scope : Scope := [("rf", rf.iface), ("idx", idx.iface), ("acc", acc.iface)]

/-- `rule step = acc.wr0(acc.rd0 + rf.rd0(idx.rd0)); idx.wr0(idx.rd0 + 1)`.
The address wraps around, so every four cycles `acc` gains
`0 + 3 + 6 + 9`. -/
def step : Rule scope where
  name := "step"
  clock := "clk"
  body :=
    .seq (.wr .p0 2 (.binop .add (.rd .p0 2) (.memRd .p0 0 (.rd .p0 1))))
      (.wr .p0 1 (inc (.rd .p0 1)))

/-- The one rule, alone in the schedule. -/
def body : Body scope := .noMethods [step] (Body.singleClock "clk" [.ruleAt 0])

/-- The rule over the memory and its registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body (.cons "rf" (.mem rf) (.cons "idx" (.reg idx) (.cons "acc" (.reg acc) .nil)))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "memSum"
  iface := .onClocks ["clk"]
  top := module

end memSum

/-! ## `memFwd`: forwarding by address

A port-1 read of a memory sees what an earlier rule of the cycle wrote
through port 0 at the same address, and the memory's contents at any
other. A rule may call `rf.rd1` once (the static β check: a read takes an
address, and a port reads one address per rule), so the two reads are two
rules. -/

namespace memFwd

/-- Four bytes, the entry at address `a` holding `0xa0 + a`. -/
def rf : Mem where
  addr := 2
  data := 8
  clock := "clk"
  init a := 0xa0 + a.setWidth 8

/-- What `writer` writes at address 0. -/
def x : Reg := .mk' (.bits 8) 0x2a

/-- Where `readSame` copies address 0. -/
def y : Reg := .mk' (.bits 8) 0

/-- Where `readOther` copies address 1. -/
def z : Reg := .mk' (.bits 8) 0

/-- `rf`, `x`, `y`, `z`. -/
def scope : Scope := [("rf", rf.iface), ("x", x.iface), ("y", y.iface), ("z", z.iface)]

/-- `rule writer = rf.wr0(0, x.rd0)` -/
def writer : Rule scope where
  name := "writer"
  clock := "clk"
  body := .memWr .p0 0 (.const 0) (.rd .p0 1)

/-- `rule readSame = y.wr0(rf.rd1(0))`: sees `writer`'s write, forwarded. -/
def readSame : Rule scope where
  name := "readSame"
  clock := "clk"
  body := .wr .p0 2 (.memRd .p1 0 (.const 0))

/-- `rule readOther = z.wr0(rf.rd1(1))`: another address, so it sees the
memory as the cycle started. -/
def readOther : Rule scope where
  name := "readOther"
  clock := "clk"
  body := .wr .p0 3 (.memRd .p1 0 (.const 1))

/-- `[writer; readSame; readOther]`: all three fire in every cycle. -/
def body : Body scope :=
  .noMethods [writer, readSame, readOther]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2])

/-- The rules over the memory and the registers. -/
def module : Module (.onClocks ["clk"]) :=
  .node' body
    (.cons "rf" (.mem rf) (.cons "x" (.reg x) (.cons "y" (.reg y) (.cons "z" (.reg z) .nil))))

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "memFwd"
  iface := .onClocks ["clk"]
  top := module

end memFwd

/-! ## `memConflict`: the memory is the unit of conflicts

Two rules write different addresses of one memory through port 0 in one
cycle. Different registers would not conflict; entries of a memory do,
since the memory has one port-0 write per cycle. The second rule aborts
in every cycle (Kôika's Write0), as `read_r` does in `blocked`, while
running the two one at a time lets both write. -/

namespace memConflict

/-- Four bytes, all zero. -/
def rf : Mem := .mk' 2 8 0

/-- `rf`. -/
def scope : Scope := [("rf", rf.iface)]

/-- `rule first = rf.wr0(0, 0x11)` -/
def first : Rule scope where
  name := "first"
  clock := "clk"
  body := .memWr .p0 0 (.const 0) (.const 0x11)

/-- `rule second = rf.wr0(1, 0x22)` -/
def second : Rule scope where
  name := "second"
  clock := "clk"
  body := .memWr .p0 0 (.const 1) (.const 0x22)

/-- `[first; second]` -/
def body : Body scope := .noMethods [first, second] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over the memory. -/
def module : Module (.onClocks ["clk"]) := .node' body (.cons "rf" (.mem rf) .nil)

/-- A design with no inputs or outputs. -/
def design : Design where
  name := "memConflict"
  iface := .onClocks ["clk"]
  top := module

end memConflict

/-! ## `dma`: a reader and a writer over the library's memory controller

A DMA-style engine on the library's externs (`Tuna.Externs`): the memory
controller `ddr` as `mem`, the cycle counter `tick` as `t` and the
pseudo-random source `random` as `rng`, all on the design's one clock,
`sys`, which the externs' interfaces name as the design chooses. `reader` reads the addresses 0 to
7 in turn, `writer` writes them in turn with the cycle count mixed with a
random number, and `drain` adds the responses to a checksum when the
random number is odd. Its schedule follows the controller's rule orders:
`drain` reads the response and dequeues it, then `reader` issues a read
and `writer` a write, so that `deq`, `read` and `write` come in method
order; `reseed` calls `rng.seed` after every read of `rng.value`.

Every path through the controller shows in a run: a read that refuses
when the read queue is full (four reads in flight or waiting, `drain`
being slower than `reader`), a write that refuses when its queue is full
(two writes in flight, one issued every cycle, with a latency of four), a
`deq` that refuses when no response is ready, and the response path. The
synchronous reset `rst` puts the registers and the externs back as they
started. -/

namespace dma

/-- The design's clock. -/
def clock : String := "sys"

/-- The address `reader` reads next. -/
def raddr : Reg := .mk' (.bits 3) 0 (clock := clock) (reset := some "rst")

/-- The address `writer` writes next. -/
def waddr : Reg := .mk' (.bits 3) 0 (clock := clock) (reset := some "rst")

/-- The sum of the responses `drain` took. -/
def sum : Reg := .mk' (.bits 32) 0 (clock := clock) (reset := some "rst")

/-- How many responses `drain` took. -/
def count : Reg := .mk' (.bits 8) 0 (clock := clock) (reset := some "rst")

/-- The design's synchronous reset, on `clock`, which the registers and the
externs sample. -/
def rst : ResetPort := ⟨"rst", clock, .sync, .high⟩

/-- `raddr`, `waddr`, `sum`, `count` (0 to 3), then the externs `mem`, `t`,
`rng` (4 to 6), each connected to the clock and the reset. -/
def scope : Scope :=
  [("raddr", raddr.iface), ("waddr", waddr.iface), ("sum", sum.iface), ("count", count.iface),
   ("mem", Externs.Ddr.iface clock [rst]), ("t", Externs.Tick.iface clock [rst]),
   ("rng", Externs.Random.iface clock [rst])]

/-- ```
rule drain =
  if slice[0, 1](rng.value) then
    sum.wr0(sum.rd0 + mem.data);
    count.wr0(count.rd0 + 1);
    mem.deq()
```
When the random number is odd, takes the response: `mem.deq()` refuses,
and the rule aborts, if none is ready. -/
def drain : Rule scope where
  name := "drain"
  clock := clock
  body :=
    .ifThen (.unop (.slice 0 1) (.call 6 0 .skip))
      (.seq (.wr .p0 2 (.binop .add (.rd .p0 2) (.call 4 1 .skip)))
        (.seq (.wr .p0 3 (inc (.rd .p0 3))) (.act 4 0 .skip)))

/-- `rule reader = mem.read(zext[16](raddr.rd0)); raddr.wr0(raddr.rd0 + 1)`.
When the read queue is full the read refuses, the rule aborts and
`raddr` stays. -/
def reader : Rule scope where
  name := "reader"
  clock := clock
  body := .seq (.act 4 1 (.unop (.zext 16) (.rd .p0 0))) (.wr .p0 0 (inc (.rd .p0 0)))

/-- `rule writer = mem.write(zext[16](waddr.rd0), t.count ^ rng.value);
waddr.wr0(waddr.rd0 + 1)`. When the write queue is full the write
refuses and `waddr` stays. -/
def writer : Rule scope where
  name := "writer"
  clock := clock
  body :=
    .seq
      (.act 4 2 (.binop .concat (.unop (.zext 16) (.rd .p0 1))
        (.binop .xor (.call 5 0 .skip) (.call 6 0 .skip))))
      (.wr .p0 1 (inc (.rd .p0 1)))

/-- `rule reseed = if slice[0, 4](t.count) == 15 then rng.seed(sum.rd0)`:
every sixteen cycles the checksum seeds the generator, after `drain` and
`writer` have read it. -/
def reseed : Rule scope where
  name := "reseed"
  clock := clock
  body := .ifThen (.binop .eq (.unop (.slice 0 4) (.call 5 0 .skip)) (.const 15)) (.act 6 0 (.rd .p0 2))

/-- The design's ports, the clock and the reset, and its output, the
checksum. -/
def iface : Interface where
  clocks := [clock]
  resets := [rst]
  values := [⟨"checksum", .unit, .bits 32, clock⟩]
  actions := []

/-- `checksum() = sum.rd0` -/
def checksum : Action scope [("arg", .unit)] (.bits 32) := .rd .p0 2

/-- `[value checksum; drain; reader; writer; reseed]`: the output reads the
checksum as the cycle starts; then the controller's calls in method
order. -/
def body : Body scope where
  iface := iface
  rules := [drain, reader, writer, reseed]
  values := (ValueBodies.cons checksum .nil : ValueBodies scope iface.values).get
  actions := (ActionBodies.nil : ActionBodies scope iface.actions).get
  schedule := Body.singleClock clock [.valueAt 0, .ruleAt 0, .ruleAt 1, .ruleAt 2, .ruleAt 3]

/-- The rules over the registers and the library's externs, which the
instances name as the library does: `mem` is a `ddr`, `t` a `tick`,
`rng` a `random`. -/
def module : Module iface :=
  .node' body
    (.cons "raddr" (.reg raddr) (.cons "waddr" (.reg waddr) (.cons "sum" (.reg sum)
      (.cons "count" (.reg count) (.cons "mem" (.extern "ddr" (Externs.Ddr.iface clock [rst]) [])
        (.cons "t" (.extern "tick" (Externs.Tick.iface clock [rst]) [])
          (.cons "rng" (.extern "random" (Externs.Random.iface clock [rst]) []) .nil)))))))

/-- One clock, `sys`, and a synchronous reset, `rst`, which the registers
and the externs sample. -/
def design : Design where
  name := "dma"
  iface := iface
  top := module

end dma

/-! ## `clockDomains`: the library's externs on two clocks

The library's externs on the clocks a design chooses: a fast clock,
`fast`, and a slow one, `slow`, with a synchronous reset `rstSlow` on the
slow one and an asynchronous reset `rstFast` on the fast one. The memory
controller `mem` (a `ddr`) and the counter `st` (a `tick`) are on `slow`,
and count its ticks only: a read is ready four ticks of `slow` after its
call, however many ticks of `fast` come between. The counter `ft` (a
`tick`) and the generator `rng` (a `random`) are on `fast`. A reset
reaches the externs of its own clock only: `rstSlow` puts `mem` and `st`
back with `addr` and `sum`, and leaves `ft` and `rng` alone, and
`rstFast` puts `ft`, `rng` and `seen` back, at once or at a tick of
`fast`, and leaves `mem` and `st` alone. `take` adds a ready response to
`sum` and dequeues it, `issue` reads the addresses 0 to 7 in turn, and
`store` writes the address of the slow count with the fast count mixed
with a random number; on `fast`, every eighth tick `reseed` seeds `rng`
with `seen`, and `sample` copies the slow count to `seen`. The value
calls of one domain's externs from rules of the other are clock
crossings, which the lints report. -/

namespace clockDomains

/-- The address `issue` reads next, on `slow`. -/
def addr : Reg := .mk' (.bits 3) 0 (clock := "slow") (reset := some "rstSlow")

/-- The sum of the responses `take` took, on `slow`. -/
def sum : Reg := .mk' (.bits 32) 0 (clock := "slow") (reset := some "rstSlow")

/-- The slow count as `sample` saw it, on `fast`; `rstFast` resets it. -/
def seen : Reg := .mk' (.bits 32) 0 (clock := "fast") (reset := some "rstFast")

/-- The synchronous reset of `slow`. -/
def rstSlow : ResetPort := ⟨"rstSlow", "slow", .sync, .high⟩

/-- The asynchronous reset of `fast`. -/
def rstFast : ResetPort := ⟨"rstFast", "fast", .async, .high⟩

/-- `addr`, `sum`, `seen` (0 to 2), then the externs `mem` and `st` on
`slow` and `ft` and `rng` on `fast` (3 to 6), each connected to the reset
of its clock. -/
def scope : Scope :=
  [("addr", addr.iface), ("sum", sum.iface), ("seen", seen.iface),
   ("mem", Externs.Ddr.iface "slow" [rstSlow]), ("st", Externs.Tick.iface "slow" [rstSlow]),
   ("ft", Externs.Tick.iface "fast" [rstFast]), ("rng", Externs.Random.iface "fast" [rstFast])]

/-- `rule take @slow = if mem.valid then sum.wr0(sum.rd0 + mem.data);
mem.deq()`: takes a ready response. -/
def take : Rule scope where
  name := "take"
  clock := "slow"
  body := .ifThen (.call 3 0 .skip) (.seq (.wr .p0 1 (.binop .add (.rd .p0 1) (.call 3 1 .skip)))
    (.act 3 0 .skip))

/-- `rule issue @slow = mem.read(zext[16](addr.rd0)); addr.wr0(addr.rd0 +
1)`, refused while the read queue is full. -/
def issue : Rule scope where
  name := "issue"
  clock := "slow"
  body := .seq (.act 3 1 (.unop (.zext 16) (.rd .p0 0))) (.wr .p0 0 (inc (.rd .p0 0)))

/-- `rule store @slow = mem.write(zext[16](slice[0, 3](st.count)),
ft.count ^ rng.value)`, refused while the write queue is full. -/
def store : Rule scope where
  name := "store"
  clock := "slow"
  body := .act 3 2 (.binop .concat (.unop (.zext 16) (.unop (.slice 0 3) (.call 4 0 .skip)))
    (.binop .xor (.call 5 0 .skip) (.call 6 0 .skip)))

/-- `rule sample @fast = seen.wr0(st.count)`. -/
def sample : Rule scope where
  name := "sample"
  clock := "fast"
  body := .wr .p0 2 (.call 4 0 .skip)

/-- `rule reseed @fast = if slice[0, 3](ft.count) == 7 then
rng.seed(seen.rd0)`. -/
def reseed : Rule scope where
  name := "reseed"
  clock := "fast"
  body := .ifThen (.binop .eq (.unop (.slice 0 3) (.call 5 0 .skip)) (.const 7)) (.act 6 0 (.rd .p0 2))

/-- The design's output, the sum, on `slow`. -/
def iface : Interface where
  clocks := ["fast", "slow"]
  resets := [rstSlow, rstFast]
  values := [⟨"total", .unit, .bits 32, "slow"⟩]
  actions := []

/-- `total() = sum.rd0` -/
def total : Action scope [("arg", .unit)] (.bits 32) := .rd .p0 1

/-- `[reseed; sample]` on `fast`, so that `reseed` reads `seen` before
`sample` writes it; `[value total; take; issue; store]` on `slow`, the
controller's calls in method order. -/
def body : Body scope where
  iface := iface
  rules := [take, issue, store, sample, reseed]
  values := (ValueBodies.cons total .nil : ValueBodies scope iface.values).get
  actions := (ActionBodies.nil : ActionBodies scope iface.actions).get
  schedule := Body.perClock
    [("fast", [.ruleAt 4, .ruleAt 3]), ("slow", [.valueAt 0, .ruleAt 0, .ruleAt 1, .ruleAt 2])]

/-- The rules over the registers and the library's externs on two
clocks. -/
def module : Module iface :=
  .node' body
    (.cons "addr" (.reg addr) (.cons "sum" (.reg sum) (.cons "seen" (.reg seen)
      (.cons "mem" (.extern "ddr" (Externs.Ddr.iface "slow" [rstSlow]) [])
        (.cons "st" (.extern "tick" (Externs.Tick.iface "slow" [rstSlow]) [])
          (.cons "ft" (.extern "tick" (Externs.Tick.iface "fast" [rstFast]) [])
            (.cons "rng" (.extern "random" (Externs.Random.iface "fast" [rstFast]) []) .nil)))))))

/-- Two clocks, `fast` then `slow`, a synchronous reset on `slow` and an
asynchronous one on `fast`. -/
def design : Design where
  name := "clockDomains"
  iface := iface
  top := module

end clockDomains

/-! ## `resetDomains`: externs on two clocks and their resets

Two clocks, `clkA` and `clkB`, each with a synchronous reset (`rstA`,
`rstB`) and an asynchronous one (`arstA`, `arstB`), and an accumulator on
each, `accA` and `accB`, both the example's own extern `accum`
(`accDenot`). A reset reaches an extern exactly when it is one of the
extern's reset ports: `accA` is connected to `rstA` and `arstA`, which put
it back to 0 and leave `accB` alone, and `accB` to `rstB` and `arstB`,
the other way round, at the commit of a tick of their clock in which they are
asserted, after the cycle's calls, and the asynchronous ones at once too.
`bumpA` adds 1 to `accA` and `bumpB` adds 2 to `accB`; `lookA`, on
`clkA`, copies `accB` into `seenA`, which `rstA` resets, and `lookB`, on
`clkB`, copies `accA` into `seenB`, which `arstB` resets, each a value
call across the clock domains; the outputs `outA` and `outB` read the two
registers as the ticks of their clocks start. The accumulators change
only through their calls (`Denot.CallDriven`), so one rule at a time
explains every tick of the design, resets included. -/

namespace resetDomains

/-- An accumulator of bytes on the clock `c` with the reset ports `rs`:
`peek` reads it, and `add` adds to it, modulo 256. -/
def accIface (c : String) (rs : List ResetPort) : Interface where
  clocks := [c]
  resets := rs
  values := [⟨"peek", .unit, .bits 8, c⟩]
  actions := [⟨"add", .bits 8, c⟩]

/-- The accumulator's meaning: its sum, from 0. A reset of one of its reset
ports puts it back to 0 and the end of a cycle changes nothing, so its
state changes between resets only through its calls. -/
def accDenot (c : String) (rs : List ResetPort) : Denot (accIface c rs) where
  State := BitVec 8
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [accIface])
  action
    | ⟨0, _⟩, s, v => .ok (BitVec.add s v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [accIface])
  reset q s := if rs.any (q ·.name) then 0 else s
  tick _ s := s
  format s := Externs.showBits s

/-- What `lookA` saw of `accB`, on `clkA`; `rstA` resets it. -/
def seenA : Reg := .mk' (.bits 8) 0 (clock := "clkA") (reset := some "rstA")

/-- What `lookB` saw of `accA`, on `clkB`; `arstB` resets it. -/
def seenB : Reg := .mk' (.bits 8) 0 (clock := "clkB") (reset := some "arstB")

/-- The resets of `clkA`, synchronous and asynchronous. -/
def resetsA : List ResetPort := [⟨"rstA", "clkA", .sync, .high⟩, ⟨"arstA", "clkA", .async, .high⟩]

/-- The resets of `clkB`, synchronous and asynchronous. -/
def resetsB : List ResetPort := [⟨"rstB", "clkB", .sync, .high⟩, ⟨"arstB", "clkB", .async, .high⟩]

/-- `accA`, `accB`, `seenA`, `seenB`, each accumulator connected to the
resets of its clock. -/
def scope : Scope :=
  [("accA", accIface "clkA" resetsA), ("accB", accIface "clkB" resetsB), ("seenA", seenA.iface),
   ("seenB", seenB.iface)]

/-- `rule lookA @clkA = seenA.wr0(accB.peek())`, across the domains. -/
def lookA : Rule scope := ⟨"lookA", "clkA", .wr .p0 2 (.call 1 0 .skip)⟩

/-- `rule bumpA @clkA = accA.add(1)`. -/
def bumpA : Rule scope := ⟨"bumpA", "clkA", .act 0 0 (.const 1)⟩

/-- `rule lookB @clkB = seenB.wr0(accA.peek())`, across the domains. -/
def lookB : Rule scope := ⟨"lookB", "clkB", .wr .p0 3 (.call 0 0 .skip)⟩

/-- `rule bumpB @clkB = accB.add(2)`. -/
def bumpB : Rule scope := ⟨"bumpB", "clkB", .act 1 0 (.const 2)⟩

/-- The design's ports, two clocks and the resets of each, and its
outputs, `seenA` on `clkA` and `seenB` on `clkB`. -/
def iface : Interface where
  clocks := ["clkA", "clkB"]
  resets := resetsA ++ resetsB
  values := [⟨"outA", .unit, .bits 8, "clkA"⟩, ⟨"outB", .unit, .bits 8, "clkB"⟩]
  actions := []

/-- `outA() = seenA.rd0` -/
def outA : Action scope [("arg", .unit)] (.bits 8) := .rd .p0 2

/-- `outB() = seenB.rd0` -/
def outB : Action scope [("arg", .unit)] (.bits 8) := .rd .p0 3

/-- `[value outA; lookA; bumpA]` on `clkA`, `[value outB; lookB; bumpB]` on
`clkB`. -/
def body : Body scope where
  iface := iface
  rules := [lookA, bumpA, lookB, bumpB]
  values := (ValueBodies.cons outA (.cons outB .nil) : ValueBodies scope iface.values).get
  actions := (ActionBodies.nil : ActionBodies scope iface.actions).get
  schedule := Body.perClock
    [("clkA", [.valueAt 0, .ruleAt 0, .ruleAt 1]), ("clkB", [.valueAt 1, .ruleAt 2, .ruleAt 3])]

/-- The rules over the two accumulators and two registers. -/
def module : Module iface :=
  .node' body
    (.cons "accA" (.extern "accum" (accIface "clkA" resetsA) [])
      (.cons "accB" (.extern "accum" (accIface "clkB" resetsB) [])
        (.cons "seenA" (.reg seenA) (.cons "seenB" (.reg seenB) .nil))))

/-- Two clocks, each with a synchronous and an asynchronous reset. -/
def design : Design where
  name := "resetDomains"
  iface := iface
  top := module

/-- The accumulators, the example's own externs, on each clock. -/
def table : List (String × (Σ I : Interface, Denot I)) :=
  [("accum", ⟨accIface "clkA" resetsA, accDenot "clkA" resetsA⟩),
   ("accum", ⟨accIface "clkB" resetsB, accDenot "clkB" resetsB⟩)]

/-- The oracle of the accumulators (`table`). -/
def oracle : Oracle := .ofList table

end resetDomains

/-! ## `resetLevels`: resets read as values

A design that reads its resets: `rst`, synchronous, and `arst`,
asynchronous, both on `clk`. A module reads a reset through its level, a
leaf of its own (`Module.rst`), whose value method `asserted` says whether
the reset is asserted: a tick of `clk` sets the levels from what it
asserts before its schedule, so that `record` reads them in the tick that
asserts them, but an asynchronous reset asserted in a tick rises at the
tick's edge, after the schedule, as the registers and externs take it
there; an asynchronous reset between ticks raises its level at once, and
it stays raised until the next tick of `clk`. `tally` counts the ticks of
`clk`, from 0 again after `rst`; `record` copies the two levels into
`inReset` and `inAsync`; `hold`, on `slow`, copies `arst`'s level into
`held`, a value call across the clock domains; the sub-module `q` reads
`rst` too, through a level of its own; and the output `levels` returns
`q.busy ++ arst.asserted`. -/

namespace resetLevels

/-- The ticks of `clk` since the start or the last `rst`. -/
def count : Reg := .mk' (.bits 8) 0 (reset := some "rst")

/-- `rst`'s level as `record` read it. -/
def inReset : Reg := .mk' .bool 0

/-- `arst`'s level as `record` read it. -/
def inAsync : Reg := .mk' .bool 0

/-- `arst`'s level as `hold`, on `slow`, read it. -/
def held : Reg := .mk' .bool 0 (clock := "slow")

/-- `q`'s ports, `clk` and `rst`, and what it offers: `busy`, whether `rst`
is asserted. -/
def watchIface : Interface where
  clocks := ["clk"]
  resets := [⟨"rst", "clk", .sync, .high⟩]
  values := [⟨"busy", .unit, .bool, "clk"⟩]
  actions := []

/-- `q`'s scope: the level of `rst`. -/
def watchScope : Scope := [("rst", Interface.resetLevel "clk")]

/-- `method busy(arg) = rst.asserted` -/
def watchBody : Body watchScope where
  iface := watchIface
  rules := []
  values := (ValueBodies.cons (.call 0 0 .skip) .nil : ValueBodies watchScope watchIface.values).get
  actions := (ActionBodies.nil : ActionBodies watchScope watchIface.actions).get
  schedule := fun _ => []

/-- `q`: a module that reads `rst`. -/
def watch : Module watchIface := .node' watchBody (.cons "rst" (.rst "rst" "clk") .nil)

/-- `count`, `inReset`, `inAsync`, `held`, `q`, and the levels of `rst`
and `arst`, last. -/
def scope : Scope :=
  [("count", count.iface), ("inReset", inReset.iface), ("inAsync", inAsync.iface),
   ("held", held.iface), ("q", watchIface), ("rst", Interface.resetLevel "clk"),
   ("arst", Interface.resetLevel "clk")]

/-- `rule tally @clk = count.wr0(count.rd0 + 1)` -/
def tally : Rule scope := ⟨"tally", "clk", .wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))⟩

/-- `rule record @clk = inReset.wr0(rst.asserted); inAsync.wr0(arst.asserted)` -/
def record : Rule scope :=
  ⟨"record", "clk", .seq (.wr .p0 1 (.call 5 0 .skip)) (.wr .p0 2 (.call 6 0 .skip))⟩

/-- `rule hold @slow = held.wr0(arst.asserted)`, across the domains. -/
def hold : Rule scope := ⟨"hold", "slow", .wr .p0 3 (.call 6 0 .skip)⟩

/-- The design's ports, two clocks and the resets of `clk`, and its
output, `levels`. -/
def iface : Interface where
  clocks := ["clk", "slow"]
  resets := [⟨"rst", "clk", .sync, .high⟩, ⟨"arst", "clk", .async, .high⟩]
  values := [⟨"levels", .unit, .bits 2, "clk"⟩]
  actions := []

/-- `levels() = q.busy ++ arst.asserted` -/
def levels : Action scope [("arg", .unit)] (.bits 2) :=
  .binop .concat (.call 4 0 .skip) (.call 6 0 .skip)

/-- `[value levels; tally; record]` on `clk`, `[hold]` on `slow`. -/
def body : Body scope where
  iface := iface
  rules := [tally, record, hold]
  values := (ValueBodies.cons levels .nil : ValueBodies scope iface.values).get
  actions := (ActionBodies.nil : ActionBodies scope iface.actions).get
  schedule := Body.perClock [("clk", [.valueAt 0, .ruleAt 0, .ruleAt 1]), ("slow", [.ruleAt 2])]

/-- The rules over the registers, `q` and the levels. -/
def module : Module iface :=
  .node' body
    (.cons "count" (.reg count) (.cons "inReset" (.reg inReset) (.cons "inAsync" (.reg inAsync)
      (.cons "held" (.reg held) (.cons "q" watch (.cons "rst" (.rst "rst" "clk")
        (.cons "arst" (.rst "arst" "clk") .nil)))))))

/-- Two clocks, a synchronous and an asynchronous reset on `clk`. -/
def design : Design where
  name := "resetLevels"
  iface := iface
  top := module

end resetLevels

/-! ## The registry -/

/-- An example design, the oracle that gives its externs a meaning, and
the externs that oracle covers besides the library's, by name and
interface: what `tuna check` holds the design's externs to, with the
library (`Externs.unbound`). -/
structure Entry where
  /-- The design's name, which is how the `tuna` program refers to it. -/
  name : String
  design : Design
  oracle : Oracle
  externs : List (String × Interface)

/-- The entry for `design` under `oracle`, named as the design is. The
oracle is the library's unless told otherwise; `tuna check` holds the
design's externs to the library's. -/
def Entry.of (design : Design) (oracle : Oracle := Externs.oracle) : Entry :=
  ⟨design.name, design, oracle, []⟩

/-- The entry for `design` whose externs are those of `table`, then the
library's (`Externs.oracleWith`, which takes the first entry of a name and
an interface), named as the design is. -/
def Entry.withExterns (design : Design) (table : List (String × (Σ I : Interface, Denot I))) :
    Entry :=
  ⟨design.name, design, Externs.oracleWith table, table.map fun (n, ⟨I, _⟩) => (n, I)⟩

/-- Every example design, in the order of this file. `pipeline` and
`resetDomains` have externs of their own, and `dma` and `clockDomains`
use the library's; every example runs under the library's oracle, after
its own externs. (`fifo1` and `fifo2` are modules, not designs: `fifoPipe`,
`fifoPipe2` and `fjfjViolation` use them.) -/
def all : List Entry :=
  [.of increment.design, .of swap.design, .of aborts.design, .of conditionalAbort.design,
   .of collatz.design, .of collatzEhr.design, .of fwd.design, .of blocked.design,
   .of parallel.design, .of oraat.design, .withExterns pipeline.design pipeline.table,
   .of fifoPipe.design, .of fifoPipe2.design, .of fjfjViolation.design, .of twoClocks.design,
   .of io.design,
   .of memSum.design, .of memFwd.design, .of memConflict.design, .of dma.design,
   .of clockDomains.design, .withExterns resetDomains.design resetDomains.table,
   .of resetLevels.design]

/-- The example called `name`, if there is one. -/
def find (name : String) : Option Entry := all.find? (·.name == name)

end Tuna.Examples
