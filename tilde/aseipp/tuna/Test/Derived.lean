-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
public import Tuna.Proofs.Oraat
public import Test.Common
-- Lets `#guard` parse, elaborate, run and compile designs while this module
-- elaborates.
meta import Tuna.Driver
meta import Tuna.Proofs.Oraat
meta import Test.Common

/-!
# Derived resets

A derived reset is a reset of a module computed from a boolean expression
of the module (`DerivedReset`, `notes/design.md`, "Modules"):
`examples/derived.tuna`, whose text is `derivedText` (the test's program
checks that the file is it, and the stimulus), makes an asynchronous
power-on reset from an active-low port and an extern's count, binds it to
a synchronizer, and derives the design's synchronous active-low reset from
the synchronizer's output. Here: the IR the elaborator gives, the printer
and the flattening (which hoists a sub-module's derived resets by their
paths) read back, the trace the same as written, flattened, reprinted,
unoptimized and through the circuits, the kernel's `settle` and `reset`
events, the steps a tick stands for with its settles, the elaboration
errors, the problems and lints of derived resets, and the SystemVerilog and
C++ the backends print.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Driver Tuna.Test

/-- `examples/derived.tuna`. -/
def derivedText : String := r#"// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// Derived resets (notes/design.md, "Modules", derived resets): resets
// computed from expressions of the design. An external active-low reset,
// `ext_n`, and a free-running `tick`, standing for an IP's lock output, make
// an asynchronous power-on reset, `por`, asserted while `ext_n` is or for the
// first three cycles. A two-flop synchronizer on `por` makes the design's
// synchronous active-low reset, `srst`, its output: a counter and an extern
// run on it. `in_reset` restates the reset's condition: a module reads its
// own derived reset by its condition. `in_por` reads `por` through the
// synchronizer's level of its port: a sub-module bound to a derived reset
// reads it as it reads a reset port.

design derived
module sync() @(clk, rst : async @clk) : {
    value out_n : unit -> bool @clk;
    value busy : unit -> bool @clk }
  reg s1 : bool @clk = 0 reset rst
  reg s2 : bool @clk = 0 reset rst
  reset held = rst
  rule shift @clk =
    s1.wr0(1);
    s2.wr0(s1.rd0)
  method out_n(arg) =
    s2.rd0
  method busy(arg) =
    held.asserted
  schedule clk = [shift]
module top @(clk, ext_n : async low @clk) : {
    value count : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value in_reset : unit -> bool @clk;
    value in_por : unit -> bool @clk }
  extern ip = tick : { value count : unit -> bits 32 @clk } @(clk)
  reset ext = ext_n
  reset por : async @clk = ext.asserted || ip.count <u 3
  inst s = sync() @(clk, por)
  reset srst : sync low @clk = s.out_n
  reg n : bits 8 @clk = 0 reset srst
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, srst)
  rule step @clk =
    n.wr0(n.rd0 + 1)
  method count(arg) =
    n.rd0
  method ticks(arg) =
    t.count
  method in_reset(arg) =
    not(s.out_n)
  method in_por(arg) =
    s.busy
  schedule clk = [value count; value ticks; value in_reset; value in_por; step; inst s]
"#

/-- `stimuli/derived.stim`. -/
def derivedStim : String := r#"# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# `derived` (examples/derived.tuna): `por` holds for the first three ticks,
# the synchronizer releases `srst` two ticks later, and the counter and the
# extern on `srst` start; `async ext_n` asserts `por` at once, which puts the
# synchronizer back between ticks, so `srst` is asserted from the next tick's
# start and the counter and the extern restart at its edge; a tick asserting
# `ext_n` asserts `por` after its edge.
tick clk
tick clk
tick clk
tick clk
tick clk
tick clk                   # srst released: n counts from this edge
tick clk
tick clk
async ext_n                # por at once: the synchronizer back to 0
tick clk                   # srst asserted: n and t back to 0 at the edge
tick clk
tick clk
tick clk
tick clk ext_n             # por after the edge
tick clk
tick clk
tick clk
"#

/-- The example, elaborated. -/
def derived? : Option Design := (Design.parse derivedText).toOption

#guard derived?.isSome
#guard derived?.map (·.problems) == some []
#guard derived?.map (·.lints) == some []
-- The top's derived resets, by their paths, on their clocks, of their kinds;
-- the sub-module has none.
#guard derived?.map (·.derived) == some [([], "por", "clk", .async), ([], "srst", "clk", .sync)]
/-- The derived resets of a node, by name, with their polarities, and the
names of its reset namespace (`Body.resetSpace`); none of a leaf. -/
def ownResets : {I : Interface} → Module I → List (String × Polarity) × List String
  | _, .node body _ =>
    (body.derived.map fun d => (d.name, d.polarity), body.resetSpace.resets.map (·.name))
  | _, _ => ([], [])

-- Their polarities; a derived reset is in its module's reset namespace with
-- the ports.
#guard derived?.map (ownResets ·.top) ==
  some ([("por", .high), ("srst", .low)], ["ext_n", "por", "srst"])

/-! ## The printer

A derived reset prints after the module's instances, as
`reset name : kind [low] @clock =` and its condition as a method's body. -/

/-- `tuna print examples/derived.tuna`. -/
def printed : String := r#"design derived
module top @(clk, ext_n : async low @clk) : {
    value count : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value in_reset : unit -> bits 1 @clk;
    value in_por : unit -> bits 1 @clk }
  extern ip = tick : { value count : unit -> bits 32 @clk } @(clk)
  reset ext = ext_n
  inst s =
    module s @(clk, rst : async @clk) : {
        value out_n : unit -> bits 1 @clk;
        value busy : unit -> bits 1 @clk } @(clk, por)
      reg s1 : bits 1 @clk = 0x0#1 reset rst
      reg s2 : bits 1 @clk = 0x0#1 reset rst
      reset held = rst
      rule shift @clk =
        s1.wr0(0x1#1);
        s2.wr0(s1.rd0)
      method out_n(arg) =
        s2.rd0
      method busy(arg) =
        held.asserted
      schedule clk = [shift]
  reg n : bits 8 @clk = 0x00#8 reset srst
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, srst)
  reset por : async @clk =
    ext.asserted | ip.count <u 0x00000003#32
  reset srst : sync low @clk =
    s.out_n
  rule step @clk =
    n.wr0(n.rd0 + 0x01#8)
  method count(arg) =
    n.rd0
  method ticks(arg) =
    t.count
  method in_reset(arg) =
    not(s.out_n)
  method in_por(arg) =
    s.busy
  schedule clk = [value count; value ticks; value in_reset; value in_por; step;
      inst s]
"#

#guard derived?.map (·.toString ++ "\n") == some printed
-- It reads back as itself.
#guard (derived?.bind fun D => (Design.parse D.toString).toOption).map (·.toString) ==
  derived?.map (·.toString)

/-! ## The flattening

The flattening keeps the top's derived resets, and a register and an
extern on one keep its name; the synchronizer's registers are on `por`,
the derived reset their port is bound to, and its level of that port is
`por`'s. It reads back as itself. -/

/-- `tuna flatten examples/derived.tuna`. -/
def flattened : String := r#"design derived
module top @(clk, ext_n : async low @clk) : {
    value count : unit -> bits 8 @clk;
    value ticks : unit -> bits 32 @clk;
    value in_reset : unit -> bits 1 @clk;
    value in_por : unit -> bits 1 @clk }
  extern ip = tick : { value count : unit -> bits 32 @clk } @(clk)
  reset ext = ext_n
  reg s.s1 : bits 1 @clk = 0x0#1 reset por
  reg s.s2 : bits 1 @clk = 0x0#1 reset por
  reset s.held = por
  inst s.tok =
    module s.tok @(clk) : {} @(clk)
  reg n : bits 8 @clk = 0x00#8 reset srst
  extern t = tick : { value count : unit -> bits 32 @clk } @(clk, srst)
  reset por : async @clk =
    ext.asserted | ip.count <u 0x00000003#32
  reset srst : sync low @clk =
    let arg = skip in
    s.s2.rd0
  rule step @clk =
    n.wr0(n.rd0 + 0x01#8)
  rule s.shift @clk =
    s.s1.wr0(0x1#1);
    s.s2.wr0(s.s1.rd0)
  method count(arg) =
    n.rd0
  method ticks(arg) =
    t.count
  method in_reset(arg) =
    not(let arg_1 = skip in
      s.s2.rd0)
  method in_por(arg) =
    let arg_1 = skip in
    s.held.asserted
  schedule clk = [value count; value ticks; value in_reset; value in_por; step;
      s.shift]
"#

#guard derived?.map (·.flatten.toString ++ "\n") == some flattened
#guard (Design.parse flattened).toOption.map (·.toString ++ "\n") == some flattened
#guard derived?.map (·.flatten.problems) == some []

/-- A sub-module with a derived reset of its own: `q.hit`, asserted when
its counter `k` reads 3, resets its register `m`. -/
def nestedText : String := r#"design nested
module inner() @(c, r : sync @c) : { value v : unit -> bits 8 @c }
  reg k : bits 8 @c = 0 reset r
  reset hit : sync @c = k.rd0 == 3
  reg m : bits 8 @c = 0 reset hit
  rule go @c =
    k.wr0(k.rd0 + 1);
    m.wr0(m.rd0 + 1)
  method v(arg) =
    m.rd0
  schedule c = [go]
module top @(clk, rst : sync @clk) : { value v : unit -> bits 8 @clk }
  inst q = inner() @(clk, rst)
  method v(arg) =
    q.v
  schedule clk = [value v; inst q]
"#

/-- `tuna flatten` of `nestedText`: the sub-module's derived reset hoisted
to the top by its path, `q.hit`, its condition inlined, its register on it
by that name. -/
def nestedFlat : String := r#"design nested
module top @(clk, rst : sync @clk) : { value v : unit -> bits 8 @clk }
  reg q.k : bits 8 @clk = 0x00#8 reset rst
  reg q.m : bits 8 @clk = 0x00#8 reset q.hit
  inst q.tok =
    module q.tok @(c) : {} @(clk)
  reset q.hit : sync @clk =
    q.k.rd0 == 0x03#8
  rule q.go @clk =
    q.k.wr0(q.k.rd0 + 0x01#8);
    q.m.wr0(q.m.rd0 + 0x01#8)
  method v(arg) =
    let arg_1 = skip in
    q.m.rd0
  schedule clk = [value v; q.go]
"#

#guard (Design.parse nestedText).toOption.map (·.flatten.toString ++ "\n") == some nestedFlat
#guard (Design.parse nestedFlat).toOption.map (·.toString ++ "\n") == some nestedFlat
#guard (Design.parse nestedText).toOption.map (·.derivedNames) == some ["q.hit"]
#guard (Design.parse nestedFlat).toOption.map (·.derivedNames) == some ["q.hit"]

/-! ## The trace

The stimulus's trace is the same from the design as written, flattened,
reprinted, without the optimizations and through the compiled circuits. -/

/-- The design files the driver is given. -/
def files : Files :=
  [("derived.tuna", .ok derivedText), ("derived.stim", .ok derivedStim),
   ("flat.tuna", .ok flattened), ("printed.tuna", .ok printed),
   ("nested.tuna", .ok nestedText), ("nestedFlat.tuna", .ok nestedFlat)]

/-- The plain trace of the stimulus on `file`, with the given options. -/
def traceOf (opts : List String) (file : String) : String :=
  (exec (["run", "--plain"] ++ opts ++ [file, "--stimulus", "derived.stim"]) files).out

/-- The trace's lines. -/
def traceLines : List String := (traceOf [] "derived.tuna").splitOn "\n"

#guard traceOf [] "derived.tuna" == traceOf [] "flat.tuna"
#guard traceOf [] "derived.tuna" == traceOf [] "printed.tuna"
#guard traceOf [] "derived.tuna" == traceOf ["--no-opt"] "derived.tuna"
#guard traceOf [] "derived.tuna" == traceOf ["--no-opt", "--flatten"] "derived.tuna"
-- Through the circuits, whose trace leaves the externs' states out.
#guard ((traceOf [] "derived.tuna").splitOn "\n" |>.filter fun l =>
    !(l.startsWith "  ip =" || l.startsWith "  t =")) ==
  (traceOf ["--rtl"] "derived.tuna").splitOn "\n"
-- `por` holds for three ticks (`in_por`, read through the synchronizer's
-- level of its port), then the synchronizer releases `srst` two ticks
-- later, and the counter and the extern start at that edge.
#guard traceLines.contains
  ("tick 3 clk: fired step s.shift; count = 0x00#8; ticks = 0x00000000#32; in_reset = 0x1#1; " ++
    "in_por = 0x1#1")
#guard traceLines.contains
  ("tick 4 clk: fired step s.shift; count = 0x00#8; ticks = 0x00000000#32; in_reset = 0x1#1; " ++
    "in_por = 0x0#1")
#guard traceLines.contains
  ("tick 7 clk: fired step s.shift; count = 0x01#8; ticks = 0x00000001#32; in_reset = 0x0#1; " ++
    "in_por = 0x0#1")
-- `async ext_n` asserts `por` at once: the synchronizer is back at 0 between
-- ticks; `srst` is asserted from the next tick's start, and the counter and
-- the extern restart at its edge.
#guard (traceLines.dropWhile (· != "async ext_n")).take 6 ==
  ["async ext_n", "  ip = 0x00000008#32", "  s.s1 = 0x0#1", "  s.s2 = 0x0#1", "  n = 0x03#8",
   "  t = 0x00000003#32"]
#guard traceLines.contains
  ("tick 9 clk: fired step s.shift; count = 0x03#8; ticks = 0x00000003#32; in_reset = 0x1#1; " ++
    "in_por = 0x0#1")
#guard traceLines.contains
  ("tick 10 clk: fired step s.shift; count = 0x00#8; ticks = 0x00000000#32; in_reset = 0x1#1; " ++
    "in_por = 0x0#1")
-- The nested design runs the same as written and flattened: `m` back to 0
-- at the edge of the tick its counter reads 3.
#guard (exec ["run", "--plain", "nested.tuna", "8"] files).out ==
  (exec ["run", "--plain", "nestedFlat.tuna", "8"] files).out
#guard ((exec ["run", "--plain", "nested.tuna", "8"] files).out.splitOn "\n").filter
    (·.startsWith "tick") ==
  ["tick 1 clk: fired q.go; v = 0x00#8", "tick 2 clk: fired q.go; v = 0x01#8",
   "tick 3 clk: fired q.go; v = 0x02#8", "tick 4 clk: fired q.go; v = 0x03#8",
   "tick 5 clk: fired q.go; v = 0x00#8", "tick 6 clk: fired q.go; v = 0x01#8",
   "tick 7 clk: fired q.go; v = 0x02#8", "tick 8 clk: fired q.go; v = 0x03#8"]

/-! ## The kernel

`Design.Event.settle` settles the design: its asynchronous derived resets
asserted reset what they reset, and the levels bound to derived resets are
set. `Design.Event.reset rs ds` asserts the reset ports `rs` and the
derived resets named `ds` together, as a commit does. -/

namespace small

/-- A counter. -/
def k : Reg := .mk' (.bits 8) 0

/-- A register on `hit`. -/
def m : Reg := .mk' (.bits 8) 0 (reset := some "hit")

/-- A register on `late`. -/
def a : Reg := .mk' (.bits 8) 0 (reset := some "late")

/-- `k`, `m` and `a`. -/
def scope : Scope := [("k", k.iface), ("m", m.iface), ("a", a.iface)]

/-- `rule go @clk = k.wr0(k.rd0 + 1); m.wr0(m.rd0 + 1); a.wr0(a.rd0 + 1)` -/
def go : Rule scope :=
  ⟨"go", "clk", .seq (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1)))
    (.seq (.wr .p0 1 (.binop .add (.rd .p0 1) (.const 1)))
      (.wr .p0 2 (.binop .add (.rd .p0 2) (.const 1))))⟩

/-- `reset hit : sync @clk = k.rd0 == 3` -/
def hit : DerivedReset scope := ⟨"hit", "clk", .sync, .high, .binop .eq (.rd .p0 0) (.const 3)⟩

/-- `reset late : async @clk = k.rd0 == 5` -/
def late : DerivedReset scope :=
  ⟨"late", "clk", .async, .high, .binop .eq (.rd .p0 0) (.const 5)⟩

/-- A design with a synchronous derived reset `hit` and an asynchronous one
`late`, each on a register, both read off the counter `k`. -/
def design : Design where
  name := "small"
  iface := .onClocks ["clk"]
  top := .node'
    { Body.noMethods [go] (Body.singleClock "clk" [.ruleAt 0]) with derived := [hit, late] }
    (.cons "k" (.reg k) (.cons "m" (.reg m) (.cons "a" (.reg a) .nil)))

end small

#guard small.design.problems == []

/-- The registers after the kernel events `es` from the initial state. -/
def smallAfter (es : List small.design.Event) : Except Failure (List (String × Nat)) :=
  (small.design.run .fjfj O₀ es (small.design.init O₀)).map (regValues O₀ small.design.top)

-- Three fires: the counter at 3.
#guard smallAfter [.fire "go", .fire "go", .fire "go"] ==
  .ok [("k", 3), ("m", 3), ("a", 3)]
-- `hit` asserted by name resets `m`, and only `m`.
#guard smallAfter [.fire "go", .fire "go", .fire "go", .reset [] ["hit"]] ==
  .ok [("k", 3), ("m", 0), ("a", 3)]
-- A settle applies the asynchronous derived resets asserted, `late` when
-- the counter reads 5, and only then; never the synchronous `hit`.
#guard smallAfter [.fire "go", .fire "go", .fire "go", .settle] ==
  .ok [("k", 3), ("m", 3), ("a", 3)]
#guard smallAfter [.fire "go", .fire "go", .fire "go", .fire "go", .fire "go", .settle] ==
  .ok [("k", 5), ("m", 5), ("a", 0)]
-- Asserted by name, `late` resets `a` as the settle does.
#guard smallAfter
    [.fire "go", .fire "go", .fire "go", .fire "go", .fire "go", .reset [] ["late"]] ==
  .ok [("k", 5), ("m", 5), ("a", 0)]

/-! ## The steps of a tick

A tick of a design with derived resets stands for the settles after the
levels it sets and again after the levels it raises (`Design.tickSteps`),
one per pass, one more than the design has asynchronous derived resets
(`Design.settlePasses`): two for `derived`, whose `por` is one, and for
`small`, whose `late` is. Its commit's reset step names the derived resets
asserted on the state its rules started from. -/

/-- A step, printed. -/
def describe {D : Design} : TickStep D.iface → String
  | .fire name => s!"fire {name}"
  | .action m arg => s!"action {D.iface.actions[m].name}({arg.toNat})"
  | .value m arg r => s!"value {D.iface.values[m].name}({arg.toNat}) = {r.toNat}"
  | .reset rs ds => s!"reset {", ".intercalate (rs ++ ds)}"
  | .level rs b => s!"level {rs} {b}"
  | .settle => "settle"

/-- The steps of a tick of `clk` from `s`, the ports `resets` asserted. -/
def stepsFrom (D : Design) (s : D.State Externs.oracle) (resets : String → Bool := fun _ => false) :
    List String :=
  (D.tickSteps .fjfj Externs.oracle "clk" (.silent _) s resets).map describe

/-- The steps of the example's first tick. -/
def derivedSteps : List String := match derived? with
  | some D => stepsFrom D (D.start Externs.oracle)
  | none => []

-- The first tick: `ext_n`'s level, the settles (`por` asserted, the
-- synchronizer at 0), the outputs and the rules, the reset step naming the
-- derived resets asserted on the state the rules started from, and the
-- settles after the edge.
#guard derivedSteps ==
  ["level ext_n false", "settle", "settle", "value count(0) = 0", "value ticks(0) = 0",
   "value in_reset(0) = 1", "value in_por(0) = 1", "fire step", "fire s.shift", "reset por, srst",
   "settle", "settle"]

/-- The steps of the example's tick after `ticks` ticks from its start, the
ports `resets` asserted. -/
def derivedStepsAfter (ticks : Nat) (resets : String → Bool := fun _ => false) : List String :=
  match derived? with
  | some D =>
    let s := (D.runCycles .fjfj Externs.oracle (List.replicate ticks (.silent "clk"))
      (D.start Externs.oracle)).1
    stepsFrom D s resets
  | none => []

-- After `srst`'s release no derived reset is asserted, and the commit has
-- no reset step.
#guard derivedStepsAfter 7 ==
  ["level ext_n false", "settle", "settle", "value count(0) = 2", "value ticks(0) = 2",
   "value in_reset(0) = 0", "value in_por(0) = 0", "fire step", "fire s.shift", "settle",
   "settle"]
-- `ext_n` asserted at a tick: reset at the commit, its level raised after
-- the edge, and the settle after it asserts `por`.
#guard derivedStepsAfter 7 (· == "ext_n") ==
  ["settle", "settle", "value count(0) = 2", "value ticks(0) = 2", "value in_reset(0) = 0",
   "value in_por(0) = 0", "fire step", "fire s.shift", "reset ext_n", "level ext_n true", "settle",
   "settle"]

-- No derived reset asserted, none named: the reset step has the ports only.
#guard stepsFrom small.design (small.design.start Externs.oracle) ==
  ["settle", "settle", "fire go", "settle", "settle"]

/-! ## Elaboration errors

A derived reset is named once among its module's ports and derived resets
and is on a clock port; a level is of a reset port; a register, an extern
and a binding name a reset of the module, a port or a derived reset; and a
derived reset is no instance. -/

/-- The example with `old` replaced by `new`, elaborated: its error,
`line:col: message`, or `ok`. -/
def errorWith (old new : String) : String :=
  match Design.parse (derivedText.replace old new) with
  | .ok _ => "ok"
  | .error e => e.toString

#guard errorWith "reset por : async @clk" "reset ext_n : async @clk" ==
  "37:3: the derived reset ext_n is named as a port of this module"
#guard errorWith "reset srst : sync low @clk" "reset por : sync low @clk" ==
  "39:3: the derived reset por is declared twice"
#guard errorWith "reset por : async @clk" "reset por : async @clkx" ==
  "37:3: clkx is not a clock of this module; the clocks of this module are clk"
#guard errorWith "reset ext = ext_n" "reset ext = por" ==
  "36:3: por is a derived reset of this module; a level is of a reset port; read its condition"
#guard errorWith "reg n : bits 8 @clk = 0 reset srst" "reg n : bits 8 @clk = 0 reset nope" ==
  "40:3: nope is not a reset of this module; the resets of this module are ext_n, por and srst"
#guard errorWith "inst s = sync() @(clk, por)" "inst s = sync() @(clk, nope)" ==
  "38:26: nope is not a reset of this module; the resets of this module are ext_n, por and srst"
#guard errorWith "s.out_n\n  reg" "por.asserted\n  reg" ==
  "39:32: unknown instance por; the instances in scope are ip, ext, s, n and t"

/-! ## Problems

A condition reads no level of a reset bound to a derived reset
(`derivedResetReadsDerived`) and calls no action method
(`derivedResetWrites`); a sub-module's port bound to a derived reset is of
its clock, kind and polarity (`boundResetMismatch`); a register on a
derived reset is on its clock (`resetOnOtherClock`); and the derived
resets of a design, by their paths, are apart (`derivedResetNameClash`). -/

/-- `text`, elaborated: its problems, or its error. -/
def problemsOf (text : String) : Except String (List Problem) :=
  (Design.parse text).map (·.problems) |>.mapError (·.toString)

/-- `b`'s condition reads `q.l`, `q`'s level of its port `r`, which is bound
to the derived reset `a`. -/
def readsDerived : String := r#"design w1
module m() @(c, r : async @c) : { value l : unit -> bool @c }
  reset lv = r
  method l(arg) =
    lv.asserted
  schedule c = [value l]
module top @(clk, ext : async @clk) : {}
  reset e = ext
  reset a : async @clk = e.asserted
  inst q = m() @(clk, a)
  reset b : sync @clk = q.l
  reg n : bits 8 @clk = 0 reset b
  rule go @clk =
    n.wr0(n.rd0 + 1)
  schedule clk = [go; inst q]
"#

/-- `b`'s condition writes `n`. -/
def writes : String := r#"design w2
module top @(clk) : {}
  reg n : bits 8 @clk = 0
  reset b : sync @clk = n.wr0(1); 1
  rule go @clk =
    n.wr0(n.rd0 + 1)
  schedule clk = [go]
"#

/-- `q`'s synchronous port `r` bound to the asynchronous derived reset `a`. -/
def boundKind : String := r#"design w3
module m() @(c, r : sync @c) : {}
  reg x : bits 8 @c = 0 reset r
  rule go @c =
    x.wr0(x.rd0 + 1)
  schedule c = [go]
module top @(clk, ext : sync @clk) : {}
  reset e = ext
  reset a : async @clk = e.asserted
  inst q = m() @(clk, a)
  schedule clk = [inst q]
"#

/-- `q`'s active-low port `r` bound to the active-high derived reset `a`. -/
def boundPolarity : String := r#"design w4
module m() @(c, r : sync low @c) : {}
  reg x : bits 8 @c = 0 reset r
  rule go @c =
    x.wr0(x.rd0 + 1)
  schedule c = [go]
module top @(clk, ext : sync @clk) : {}
  reset e = ext
  reset a : sync @clk = e.asserted
  inst q = m() @(clk, a)
  schedule clk = [inst q]
"#

/-- A register on `slow` reset by `a`, on `clk`. -/
def otherClock : String := r#"design w5
module top @(clk, slow, ext : sync @clk) : {}
  reset e = ext
  reset a : sync @clk = e.asserted
  reg x : bits 8 @slow = 0 reset a
  rule go @slow =
    x.wr0(x.rd0 + 1)
  schedule slow = [go]
"#

#guard problemsOf readsDerived == .ok [.derivedResetReadsDerived [] "b" "q.lv"]
#guard problemsOf writes == .ok [.derivedResetWrites [] "b" "n"]
#guard problemsOf boundKind == .ok [.boundResetMismatch [] "q" "r" "a"]
#guard problemsOf boundPolarity == .ok [.boundResetMismatch [] "q" "r" "a"]
#guard problemsOf otherClock == .ok [.resetOnOtherClock [] "x" "a"]
#guard (Problem.derivedResetReadsDerived [] "b" "q.lv").format.pretty ==
  "(top): the condition of the derived reset b reads the level q.lv, of a reset bound to a " ++
    "derived reset"
#guard (Problem.derivedResetWrites [] "b" "n").format.pretty ==
  "(top): the condition of the derived reset b calls an action method of n"
-- Two derived resets of one path: the top's `q.hit`, as a flattening would
-- name `q`'s own `hit`.
#guard problemsOf (nestedText.replace "  inst q = inner() @(clk, rst)"
    "  inst q = inner() @(clk, rst)\n  reset q.hit : sync @clk = 0") ==
  .ok [.derivedResetNameClash "q.hit"]
#guard (Problem.derivedResetNameClash "q.hit").format.pretty ==
  "(design): the derived reset q.hit is named as another derived reset or a reset port of the " ++
    "design, by its path"

/-! ## Cascades and loops

An asynchronous derived reset whose condition reads what another one
resets is a cascade, which a settle's passes make exact
(`Design.settleAll`): no lint. A loop of them, each resetting what the
next one's condition reads, is a problem (`derivedResetLoop`), combinational
feedback through asynchronous resets in the RTL. -/

/-- `late`, asynchronous, reads `x`, which the asynchronous `por` resets: a
cascade. `odd` may fail. `y` is on `late` and `odd` reads it. -/
def cascade : String := r#"design l1
module top @(clk, ext : async @clk) : {}
  reset e = ext
  reg x : bits 8 @clk = 0 reset por
  reg y : bits 8 @clk = 0 reset late
  reset por : async @clk = e.asserted
  reset late : async @clk = x.rd0 == 0
  reset odd : sync @clk = if y.rd0 == 3 then abort else 0
  reg z : bits 8 @clk = 0 reset odd
  rule go @clk =
    x.wr0(x.rd0 + 1);
    y.wr0(y.rd0 + 1);
    z.wr0(z.rd0 + 1)
  schedule clk = [go]
"#

#guard (Design.parse cascade).toOption.map (·.problems) == some []
#guard (Design.parse cascade).toOption.map (·.lints) == some [.derivedResetMayFail [] "odd"]
#guard (Lint.derivedResetMayFail [] "odd").format.pretty ==
  "(top): the condition of the derived reset odd may fail, and then reads as not asserted"
-- Two asynchronous derived resets, three passes a settle; only a
-- synchronous one, one pass; none, no passes.
#guard (Design.parse cascade).toOption.map (·.settlePasses) == some 3
#guard (Design.parse (cascade.replace "async @clk = x" "sync @clk = x" |>.replace
  "por : async" "por : sync")).toOption.map (·.settlePasses) == some 1
#guard (Design.parse r#"design n0
module top @(clk) : {}
  reg x : bits 8 @clk = 0
  rule go @clk = x.wr0(x.rd0 + 1)
  schedule clk = [go]
"#).toOption.map (·.settlePasses) == some 0

/-- `a` reads `x`, which `b` resets, and `b` reads `y` through `q`'s value
method, which `a` resets: a loop. `s` reads `z`, which it resets itself.
`c` reads `x` too, which `b` resets, but nothing `c` resets is read: a
cascade off the loop, no loop of its own. -/
def loops : String := r#"design l2
module holder() @(clk, r : async @clk) : { value v : unit -> bits 8 @clk }
  reg y : bits 8 @clk = 0 reset r
  rule go @clk =
    y.wr0(y.rd0 + 1)
  method v(arg) =
    y.rd0
  schedule clk = [go]
module top @(clk) : {}
  reg x : bits 8 @clk = 0 reset b
  inst q = holder() @(clk, a)
  reg z : bits 8 @clk = 0 reset s
  reg u : bits 8 @clk = 0 reset c
  reset a : async @clk = x.rd0 == 0
  reset b : async @clk = q.v == 0
  reset s : async @clk = z.rd0 == 1
  reset c : async @clk = x.rd0 == 2
  rule go @clk =
    x.wr0(x.rd0 + 1);
    z.wr0(z.rd0 + 1);
    u.wr0(u.rd0 + 1)
  schedule clk = [go; inst q]
"#

#guard problemsOf loops ==
  .ok [.derivedResetLoop [] ["a", "b"], .derivedResetLoop [] ["s"]]
#guard (Problem.derivedResetLoop [] ["a", "b"]).format.pretty ==
  "(top): the asynchronous derived resets a, b form a loop: each resets what the next one's " ++
    "condition reads, the last the first's"
#guard (Problem.derivedResetLoop [] ["s"]).format.pretty ==
  "(top): the asynchronous derived reset s resets what its own condition reads"
-- A synchronous derived reset takes effect at a commit only: `b` synchronous
-- breaks the loop.
#guard problemsOf (loops.replace "reset b : async" "reset b : sync") ==
  .ok [.derivedResetLoop [] ["s"]]
-- `tuna check` reports them once, the tree's, which the flattening's
-- repeat.
#guard ((exec ["check", "loops.tuna"] [("loops.tuna", .ok loops)]).out.splitOn "\n").take 3 ==
  ["l2: 2 problems, 0 lints",
   "  problem: (top): the asynchronous derived resets a, b form a loop: each resets what the next " ++
     "one's condition reads, the last the first's",
   "  problem: (top): the asynchronous derived reset s resets what its own condition reads"]

/-! ## The SystemVerilog

A derived reset is a wire of its signal, of its polarity, ahead of the
logic that reads it: `por`, asynchronous and active high, `posedge por`
and `if (por)`; `srst`, synchronous and active low, `if (!srst)`, and the
extern on it given `~srst`; the synchronizer's level of its port bound to
`por` reads `por`. -/

/-- `tuna verilog examples/derived.tuna`. -/
def verilogText : String := r#"// The design derived, compiled by Tuna. One tick of a clock is one rising edge.
module derived (
  input logic clk,
  input logic ext_n,
  output logic [7:0] count_ret,
  output logic count_ok,
  output logic [31:0] ticks_ret,
  output logic ticks_ok,
  output logic in_reset_ret,
  output logic in_reset_ok,
  output logic in_por_ret,
  output logic in_por_ok
);

  // State
  logic s_s1 = 1'b0;
  logic s_s2 = 1'b0;
  logic [7:0] n = 8'h00;

  // Extern results
  wire [31:0] ip_count_ret;
  wire [31:0] t_count_ret;

  // Logic
  wire srst = s_s2;
  wire por = ~ext_n | (ip_count_ret < 32'h00000003);
  wire [7:0] n_next = n + 8'h01;
  assign in_reset_ret = ~s_s2;
  assign count_ret = n;
  assign count_ok = 1'b1;
  assign ticks_ret = t_count_ret;
  assign ticks_ok = 1'b1;
  assign in_reset_ok = 1'b1;
  assign in_por_ret = por;
  assign in_por_ok = 1'b1;
  wire step_fired = 1'b1;
  wire s_shift_fired = 1'b1;

  // Externs
  tick ip (
    .clk(clk),
    .rst(1'b0),
    .arst(1'b0),
    .count_ret(ip_count_ret)
  );
  tick t (
    .clk(clk),
    .rst(~srst),
    .arst(1'b0),
    .count_ret(t_count_ret)
  );

  // Updates
  always_ff @(posedge clk or posedge por)
    if (por) begin
      s_s1 <= 1'b0;
      s_s2 <= 1'b0;
    end else begin
      s_s1 <= 1'b1;
      s_s2 <= s_s1;
    end
  always_ff @(posedge clk)
    if (!srst) n <= 8'h00;
    else n <= n_next;
endmodule
"#

#guard (exec ["verilog", "derived.tuna"] files).out == verilogText
-- The testbench drives the ports only.
#guard ((exec ["testbench", "derived.tuna"] files).out.splitOn "\n").all fun l =>
  !((l.splitOn "top.por").length > 1 || (l.splitOn "top.srst").length > 1)

/-! ## The C++ simulator

A derived reset's condition is a function, as a value method's body, and
its assertion another; `settle()` evaluates them on the state as it is,
then applies the asynchronous ones asserted and sets the levels bound to
derived resets; a cycle sets its levels, settles, samples the derived
resets of its clock before its rules, commits with them, raises its
levels and settles again; and a run starts with a settle. -/

/-- The design's part of the model of the example's flattening
(`Cpp.designPart`). -/
def model : String := r#"
// The design's clocks and resets.
enum class clock_id { clk };
enum class reset_id { ext_n, por, srst };

// The resets asserted in a tick.
struct resets {
  bool ext_n = false;  // async on clk
};

// The environment's side of a tick: the argument of every output (value
// method) read, and whether every input (action method) is driven, and
// with what.
struct inputs {
  uint64_t count_arg = 0;
  uint64_t ticks_arg = 0;
  uint64_t in_reset_arg = 0;
  uint64_t in_por_arg = 0;
};

// What a tick did: the rules that fired, those that failed and why, and
// what each output and input of the design returned.
struct report {
  std::vector<const char*> fired;
  std::vector<std::pair<const char*, const char*>> failed;
  std::array<value_out, 4> values{};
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
  // ip: extern ip = tick : { value count : unit -> bits 32 @clk }
  // The library's tick on clk, by its provider tuna::ext::tick.
  ::tuna::ext::tick ip_impl;
  virtual bool ip_count(uint64_t arg, uint64_t& ret) { return ip_impl.count(arg, ret); }
  virtual void ip_tick(clock_id c) { if (c == clock_id::clk) ip_impl.on_tick(); }
  virtual void ip_reset(reset_id) { ip_impl.on_reset(); }
  virtual std::string ip_show() { return ip_impl.show(); }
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
  bool ext_ = false;  // the level of reset ext_n
  uint64_t s_s1 = 0x0ull;  // reg s.s1 : bits 1 @clk = 0x0#1 reset por
  uint64_t s_s2 = 0x0ull;  // reg s.s2 : bits 1 @clk = 0x0#1 reset por
  bool s_held = false;  // the level of reset por
  uint64_t n = 0x0ull;  // reg n : bits 8 @clk = 0x00#8 reset srst
};

// A cycle's log, Kôika's: per register and memory, whether it was read
// through port 1 and what was written through each port; per extern, the
// action calls. Only for what some rule or method writes.
struct log_t {
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } s_s1;
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } s_s2;
  struct { bool rd1, wr0, wr1; uint64_t data0, data1; } n;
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
  //   n.wr0(n.rd0 + 0x01#8)
  bool rule_step() {
    if (log.n.wr0 || log.n.wr1) return fail("n.rd0 after a write earlier in the cycle");
    if (acc.n.wr0 || acc.n.wr1 || acc.n.rd1) return fail("n.wr0 after a write or an rd1 in the cycle");
    acc.n.wr0 = true;
    acc.n.data0 = ((state.n + 0x1ull) & 0xffull);
    log.n = acc.n;
    return true;
  }

  // rule s.shift @clk =
  //   s.s1.wr0(0x1#1);
  //   s.s2.wr0(s.s1.rd0)
  bool rule_s_shift() {
    {
      if (acc.s_s1.wr0 || acc.s_s1.wr1 || acc.s_s1.rd1) return fail("s.s1.wr0 after a write or an rd1 in the cycle");
      acc.s_s1.wr0 = true;
      acc.s_s1.data0 = 0x1ull;
      if (log.s_s1.wr0 || log.s_s1.wr1) { why = "s.s1.rd0 after a write earlier in the cycle"; goto rollback; }
      if (acc.s_s2.wr0 || acc.s_s2.wr1 || acc.s_s2.rd1) { why = "s.s2.wr0 after a write or an rd1 in the cycle"; goto rollback; }
      acc.s_s2.wr0 = true;
      acc.s_s2.data0 = state.s_s1;
    }
    log.s_s1 = acc.s_s1;
    log.s_s2 = acc.s_s2;
    return true;
  rollback:
    acc.s_s1 = log.s_s1;
    acc.s_s2 = log.s_s2;
    return false;
  }

  // method count(arg) =
  //   n.rd0
  bool value_count(uint64_t, uint64_t& ret) {
    if (log.n.wr0 || log.n.wr1) return fail("n.rd0 after a write earlier in the cycle");
    ret = state.n;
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

  // method in_reset(arg) =
  //   not(let arg_1 = skip in
  //     s.s2.rd0)
  bool value_in_reset(uint64_t, uint64_t& ret) {
    if (log.s_s2.wr0 || log.s_s2.wr1) return fail("s.s2.rd0 after a write earlier in the cycle");
    ret = ((~state.s_s2) & 0x1ull);
    return true;
  }

  // method in_por(arg) =
  //   let arg_1 = skip in
  //   s.held.asserted
  bool value_in_por(uint64_t, uint64_t& ret) {
    ret = uint64_t(state.s_held);
    return true;
  }

  // reset por : async @clk =
  //   ext.asserted | ip.count <u 0x00000003#32
  bool derived_por(uint64_t& ret) {
    uint64_t count = 0;
    if (!ext.ip_count(0x0ull, count)) return fail("in ip.count: abort");
    ret = (uint64_t(state.ext_) | ((uint64_t)(count < 0x3ull)));
    return true;
  }
  bool asserted_por() {
    uint64_t wire = 0;
    return derived_por(wire) && wire == 1;
  }

  // reset srst : sync low @clk =
  //   let arg = skip in
  //   s.s2.rd0
  bool derived_srst(uint64_t& ret) {
    if (log.s_s2.wr0 || log.s_s2.wr1) return fail("s.s2.rd0 after a write earlier in the cycle");
    ret = state.s_s2;
    return true;
  }
  bool asserted_srst() {
    uint64_t wire = 0;
    return derived_srst(wire) && wire == 0;
  }

  // schedule clk = [value count; value ticks; value in_reset; value in_por;
  //     step; s.shift]
  void cycle_clk(const inputs& in, const resets& rs, report* rep) {
    // The levels of the resets of the clock.
    if (!rs.ext_n) state.ext_ = false;
    settle();
    // The derived resets of the clock, on the state the cycle starts in.
    log = log_t{};
    acc = log_t{};
    const bool is_por = asserted_por();
    const bool is_srst = asserted_srst();
    log = log_t{};
    acc = log_t{};
    {
      uint64_t ret = 0;
      bool ok = value_count(in.count_arg, ret);
      if (rep) rep->values[0] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_ticks(in.ticks_arg, ret);
      if (rep) rep->values[1] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_in_reset(in.in_reset_arg, ret);
      if (rep) rep->values[2] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    {
      uint64_t ret = 0;
      bool ok = value_in_por(in.in_por_arg, ret);
      if (rep) rep->values[3] = value_out{true, ok, ret, ok ? nullptr : why};
    }
    if (rule_step()) { if (rep) rep->fired.push_back("step"); }
    else if (rep) rep->failed.emplace_back("step", why);
    if (rule_s_shift()) { if (rep) rep->fired.push_back("s.shift"); }
    else if (rep) rep->failed.emplace_back("s.shift", why);
    // The commit.
    ext.ip_tick(clock_id::clk);
    if (is_por) state.s_s1 = 0x0ull;
    else if (log.s_s1.wr1) state.s_s1 = log.s_s1.data1;
    else if (log.s_s1.wr0) state.s_s1 = log.s_s1.data0;
    if (is_por) state.s_s2 = 0x0ull;
    else if (log.s_s2.wr1) state.s_s2 = log.s_s2.data1;
    else if (log.s_s2.wr0) state.s_s2 = log.s_s2.data0;
    if (is_srst) state.n = 0x0ull;
    else if (log.n.wr1) state.n = log.n.data1;
    else if (log.n.wr0) state.n = log.n.data0;
    ext.t_tick(clock_id::clk);
    if (is_srst) ext.t_reset(reset_id::srst);
    // The asynchronous resets asserted, from the edge on.
    if (rs.ext_n) state.ext_ = true;
    settle();
  }

  // An asynchronous reset between ticks: its levels are raised, every
  // register with that reset takes its initial value, and every extern with
  // that reset among its reset ports is reset.
  void async_reset(reset_id r) {
    if (r == reset_id::ext_n) {
      state.ext_ = true;
    }
    settle();
  }

  // A settle (`Design.settleAll`), one pass more than the design has
  // asynchronous derived resets, so that a cascade of them settles: each
  // pass the derived resets' conditions on the state as it is, then the
  // asynchronous ones asserted, and the levels bound to derived resets.
  void settle() {
    for (int pass = 0; pass < 2; pass++) {
      log = log_t{};
      acc = log_t{};
      const bool is_por = asserted_por();
      log = log_t{};
      acc = log_t{};
      if (is_por) state.s_s1 = 0x0ull;
      if (is_por) state.s_s2 = 0x0ull;
      state.s_held = is_por;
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
    in.ticks_arg = (uint64_t)e.out_args[1];
    in.in_reset_arg = (uint64_t)e.out_args[2];
    in.in_por_arg = (uint64_t)e.out_args[3];
    resets rs;
    rs.ext_n = e.asserted[0];
    if (e.index == 0) cycle_clk(in, rs, rep);
  }

  // The state as the trace prints it: a line per register, memory and extern.
  void print_state() {
    std::printf("  %s = %s\n", "ip", ext.ip_show().c_str());
    std::printf("  %s = %s\n", "s.s1", hex(state.s_s1, 1).c_str());
    std::printf("  %s = %s\n", "s.s2", hex(state.s_s2, 1).c_str());
    std::printf("  %s = %s\n", "n", hex(state.n, 8).c_str());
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
    if (r.values[1].ok) std::printf("; %s = %s", "ticks", hex(r.values[1].ret, 32).c_str());
    else std::printf("; %s failed: %s", "ticks", r.values[1].why);
  }
  if (r.values[2].called) {
    if (r.values[2].ok) std::printf("; %s = %s", "in_reset", hex(r.values[2].ret, 1).c_str());
    else std::printf("; %s failed: %s", "in_reset", r.values[2].why);
  }
  if (r.values[3].called) {
    if (r.values[3].ok) std::printf("; %s = %s", "in_por", hex(r.values[3].ret, 1).c_str());
    else std::printf("; %s failed: %s", "in_por", r.values[3].why);
  }
  std::printf("\n");
}

// The design's clocks, inputs, outputs and resets, by name, as a stimulus
// refers to them.
inline design_desc describe() {
  design_desc d;
  d.clocks.push_back("clk");
  d.outputs.push_back({"count", 0u, "clk"});
  d.outputs.push_back({"ticks", 0u, "clk"});
  d.outputs.push_back({"in_reset", 0u, "clk"});
  d.outputs.push_back({"in_por", 0u, "clk"});
  d.resets.push_back({"ext_n", "clk", true});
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
  m->settle();  // the state a run starts in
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

#guard (derived?.map fun D => (Cpp.designPart D.flatten).toOption) == some (some model)

/-! ## The files -/

/-- Checks that `examples/derived.tuna` and `stimuli/derived.stim`, under
the two directories given, are `derivedText` and `derivedStim`, which the
checks above are about. -/
def main (args : List String) : IO UInt32 := do
  let [examples, stimuli] := args
    | IO.eprintln "usage: derived--bin <examples dir> <stimuli dir>"; return 2
  let mut failed := false
  for (path, want) in
      [(s!"{examples}/derived.tuna", derivedText), (s!"{stimuli}/derived.stim", derivedStim)] do
    if (← IO.FS.readFile path) != want then
      IO.eprintln s!"{path} is not the text Test/Derived.lean checks; copy it there"
      failed := true
    else IO.println s!"{path}: the text Test/Derived.lean checks"
  return if failed then 1 else 0

