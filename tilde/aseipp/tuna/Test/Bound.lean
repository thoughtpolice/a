-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
-- Lets `#guard` parse, elaborate and run designs while this module
-- elaborates.
meta import Tuna.Driver

/-!
# Bindings

A sub-module's ports are bound to its parent's (`Body.binds`,
`notes/design.md`, "Modules", ports). The bindings themselves, composed
along a path; the elaborator's bindings of `examples/bound.tuna`, whose
text is `boundText` (the test's program checks that the file is it); the
flattening's, which resolve every leaf to the top's ports; the semantics
through them, in the kernel and in the cycles, tree and flattening alike;
the errors of bindings and of levels; and the printer's forms.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Driver

/-! ## Bindings -/

/-- A child's ports `c` and `r` bound to `fast` and `rstF`. -/
def σ₁ : Binding := .ofLists [("c", "fast")] [("r", "rstF")]

/-- A grandchild's ports `p` and `s` bound to the child's `c` and `r`. -/
def τ₁ : Binding := .ofLists [("p", "c")] [("s", "r")]

#guard σ₁.clock "c" == "fast" && σ₁.reset "r" == "rstF"
-- A name not listed is bound to itself, the leaf convention.
#guard σ₁.clock "d" == "d" && σ₁.reset "q" == "q"
#guard Binding.id.clock "c" == "c" && Binding.id.reset "r" == "r"
-- Composed along the path: the grandchild's `p` is the child's `c`, the top's `fast`.
#guard (σ₁.comp τ₁).clock "p" == "fast" && (σ₁.comp τ₁).reset "s" == "rstF"
#guard (Binding.id.comp σ₁).clock "c" == "fast" && (σ₁.comp .id).reset "r" == "rstF"
-- The clock ports bound to a clock, in port order.
#guard (Binding.ofLists [("p", "fast"), ("q", "fast")] []).ticking (.onClocks ["p", "q", "z"]) "fast" ==
  ["p", "q"]
#guard σ₁.ticking (.onClocks ["c"]) "slow" == []

/-! ## The example -/

/-- `examples/bound.tuna`. -/
def boundText : String := r#"// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// Sub-modules with ports of their own names, bound to the top module's
// (notes/design.md, "Modules", ports). `counter` is written on its clock
// port `c` and its reset port `r`, and instantiated twice: `a` on `fast`,
// reset by `rstF`, and `b` on `slow`, reset by `rstS`, so each instance's
// register, extern and reset level follow the top's ports their binding
// names. Its rule `step` adds the low byte of the library's `tick`, which
// counts the ticks of `c` and starts again when `r` is asserted, and waits
// while `r` is (`busy`, the level of `r`). `pair` has two clock ports, both
// bound to `fast`, so a tick of `fast` runs the schedule of `p`, then that
// of `q`, in its port order. The top reads `b` across the clocks, which
// `tuna check` lists as a clock crossing.

design bound
module counter() @(c, r : sync @c) : {
    value count : unit -> bits 8 @c;
    action add : bits 8 @c }
  reg n : bits 8 @c = 0 reset r
  extern ticks = tick : { value count : unit -> bits 32 @c } @(c, r)
  reset busy = r
  rule step @c when not(busy.asserted) =
    n.wr0(n.rd0 + slice[0,8](ticks.count))
  method count(arg) =
    n.rd0
  method add(x) =
    n.wr1(n.rd1 + x)
  schedule c = [step]
module pair() @(p, q, rp : sync @p) : {
    value both : unit -> bits 16 @p }
  reg x : bits 8 @p = 0 reset rp
  reg y : bits 8 @q = 0
  rule incX @p =
    x.wr0(x.rd0 + 1)
  rule incY @q =
    y.wr0(y.rd0 + x.rd1)
  method both(arg) =
    x.rd0 ++ y.rd0
  schedule p = [incX]
  schedule q = [incY]
module top @(fast, slow, rstF : sync @fast, rstS : sync @slow) : {
    value total : unit -> bits 8 @fast;
    value pairOut : unit -> bits 16 @fast;
    value slowCount : unit -> bits 8 @slow;
    action poke : bits 8 @fast }
  inst a = counter() @(fast, rstF)
  inst b = counter() @(slow, rstS)
  inst w = pair() @(fast, fast, rstF)
  reg sum : bits 8 @fast = 0 reset rstF
  rule collect @fast =
    sum.wr0(a.count + b.count)
  method total(arg) =
    sum.rd0
  method pairOut(arg) =
    w.both
  method slowCount(arg) =
    b.count
  method poke(x) =
    a.add(x)
  schedule fast = [value total; value pairOut; collect; inst a; inst w; action poke]
  schedule slow = [value slowCount; inst b]
"#

/-- `stimuli/bound.stim`. -/
def boundStim : String := r#"# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# `bound` (examples/bound.tuna): two instances of one counter bound to two
# clocks and two resets, and a module with two clock ports bound to one
# clock. `rstF` reaches `a`, `w` and `sum` through their bindings and not
# `b`, whose reset port is bound to `rstS`, and the other way round; each
# counter's `tick` starts again with its own reset, and its rule waits in the
# tick that asserts it, reading the reset's level through its own port.
tick fast poke=3
tick fast
tick slow
tick fast
tick slow
tick fast rstF             # a, w and sum reset; b goes on
tick fast
tick slow rstS             # b reset; a goes on
tick slow
tick fast poke=0x10
tick fast
tick slow
"#

/-- The example, elaborated. -/
def bound? : Option Design := (Design.parse boundText).toOption

/-- The binding of a node's instance `name`, if it has one. -/
def bindsOfModule : {I : Interface} → Module I → String → Option Binding
  | _, @Module.node S body _, name =>
    ((List.finRange S.length).find? (S[·].1 == name)).map body.binds
  | _, _, _ => none

/-- The binding of the top's instance `name` of `D`, if it has one. -/
def bindsOf (D : Design) (name : String) : Option Binding := bindsOfModule D.top name

/-- What a binding does to the ports `cs` and `rs`. -/
def onPorts (σ : Binding) (cs rs : List String) : List String × List String :=
  (cs.map σ.clock, rs.map σ.reset)

#guard bound?.isSome
-- Each instance's ports, bound positionally: `a` and `b` to two clocks and
-- two resets, `w`'s two clock ports to one.
#guard (bound?.bind (bindsOf · "a")).map (onPorts · ["c"] ["r"]) == some (["fast"], ["rstF"])
#guard (bound?.bind (bindsOf · "b")).map (onPorts · ["c"] ["r"]) == some (["slow"], ["rstS"])
#guard (bound?.bind (bindsOf · "w")).map (onPorts · ["p", "q"] ["rp"]) ==
  some (["fast", "fast"], ["rstF"])
-- A leaf names its parent's ports: its binding is the identity.
#guard (bound?.bind (bindsOf · "sum")).map (onPorts · ["fast"] ["rstF"]) ==
  some (["fast"], ["rstF"])
#guard bound?.map (·.problems) == some []
#guard bound?.map (fun D => D.flatten.problems) == some []
-- The rules of the tree, each on its clock as the top sees it.
#guard bound?.map (fun D => D.rules.map fun (p, n, c) => (".".intercalate (p ++ [n]), c)) ==
  some [("collect", "fast"), ("a.step", "fast"), ("b.step", "slow"), ("w.incX", "fast"),
    ("w.incY", "fast")]

/-! ## The flattening

Every leaf of the flattening is bound through the bindings along its path,
and printed in the top's names; the rules are on the top's clocks, and the
schedule of `fast` has `w`'s schedules of `p` and `q`, in that order. -/

/-- The lines of the flattening's text. -/
def flatLines : List String :=
  (bound?.map fun D => (D.flatten.toString.splitOn "\n")).getD []

#guard flatLines.contains "  reg a.n : bits 8 @fast = 0x00#8 reset rstF"
#guard flatLines.contains "  reg b.n : bits 8 @slow = 0x00#8 reset rstS"
#guard flatLines.contains
  "  extern b.ticks = tick : { value count : unit -> bits 32 @slow } @(slow, rstS)"
#guard flatLines.contains "  reset a.busy = rstF"
#guard flatLines.contains "  reg w.y : bits 8 @fast = 0x00#8"
#guard flatLines.contains "    module w.tok @(p, q) : {} @(fast, fast)"
#guard flatLines.contains "  rule b.step @slow ="
#guard flatLines.contains "  schedule slow = [value slowCount; b.step]"
#guard flatLines.contains
  "  schedule fast = [value total; value pairOut; collect; a.step; w.incX; w.incY;"
-- The flattening's bindings, composed: `b`'s register sees `slow` and `rstS`
-- through the identity of the leaf after `b`'s binding.
#guard (bound?.bind fun D => bindsOf D.flatten "b.n").map (onPorts · ["c"] ["r"]) ==
  some (["slow"], ["rstS"])
#guard (bound?.bind fun D => bindsOf D.flatten "w.tok").map (onPorts · ["p", "q"] []) ==
  some (["fast", "fast"], [])
-- Its text reads back as a design that prints the same.
#guard (bound?.bind fun D => (Design.parse D.flatten.toString).toOption).map (·.toString) ==
  bound?.map (·.flatten.toString)

/-! ## The cycles

A tick of `fast` asserting `rstF` resets `a`'s register and extern and `w`'s
register, through their bindings, and blocks `a.step`, which reads the
level of its own `r`; `b` goes on. The tree and the flattening, and the
flattening read back, run alike. -/

/-- The design files the driver is given. -/
def files : Files :=
  [("bound.tuna", .ok boundText), ("bound.stim", .ok boundStim)] ++
    match bound? with
    | some D => [("flat.tuna", .ok D.flatten.toString)]
    | none => []

/-- The plain trace of the stimulus on `file`, with the given options. -/
def traceOf (opts : List String) (file : String) : String :=
  (exec (["run", "--plain"] ++ opts ++ [file, "--stimulus", "bound.stim"]) files).out

-- The tree as written, its flattening, the flattening read back, and the
-- design as the driver runs it by default, flattened and optimized.
#guard traceOf ["--no-opt"] "bound.tuna" == traceOf ["--no-opt", "--flatten"] "bound.tuna"
#guard traceOf ["--no-opt"] "flat.tuna" == traceOf ["--no-opt"] "bound.tuna"
#guard traceOf [] "bound.tuna" == traceOf ["--no-opt"] "bound.tuna"

/-- The lines of the trace of the tick that starts with `head`, up to the next. -/
def tickLines (head : String) : List String :=
  (((traceOf ["--no-opt"] "bound.tuna").splitOn "\n").dropWhile (!·.startsWith head)).take 8

#guard tickLines "tick 4 fast [rstF]" ==
  ["tick 4 fast [rstF]: fired collect w.incX w.incY; failed a.step (abort); total = 0x04#8; " ++
    "pairOut = 0x0306#16",
   "  a.n = 0x00#8", "  a.ticks = 0x00000000#32", "  b.n = 0x01#8", "  b.ticks = 0x00000002#32",
   "  w.x = 0x00#8", "  w.y = 0x0a#8", "  sum = 0x00#8"]
#guard (tickLines "tick 3 slow [rstS]").take 5 ==
  ["tick 3 slow [rstS]: fired; failed b.step (abort); slowCount = 0x01#8",
   "  a.n = 0x00#8", "  a.ticks = 0x00000001#32", "  b.n = 0x00#8", "  b.ticks = 0x00000000#32"]

/-! ## The kernel

The kernel's events name the top's ports, and reach the sub-modules
through their bindings: a level of `rstF` is `a`'s level of `r`, so
`a.step` aborts while it is set; a reset of `rstF` puts `w`'s `x` back. -/

/-- The state the kernel reaches by the events `es` from the initial state,
printed. -/
def kernelAfter (es : (D : Design) → List D.Event) : Option String :=
  bound?.map fun D =>
    match D.run .fjfj Externs.oracle (es D) (D.init Externs.oracle) with
    | .ok s => toString (D.formatState Externs.oracle s)
    | .error f => toString f.format

#guard kernelAfter (fun _ => [.fire "w.incX", .fire "w.incX", .reset ["rstF"], .fire "w.incX"]) ==
  kernelAfter (fun _ => [.fire "w.incX"])
#guard kernelAfter (fun _ => [.fire "w.incX", .reset ["rstS"]]) ==
  kernelAfter (fun _ => [.fire "w.incX"])
#guard kernelAfter (fun _ => [.level "rstF" true, .fire "a.step"]) == some "abort"
#guard kernelAfter (fun _ => [.level "rstF" true, .level "rstF" false, .fire "a.step"]) ==
  kernelAfter (fun _ => [.fire "a.step"])
-- `b`'s level is that of `rstS`, not `rstF`.
#guard kernelAfter (fun _ => [.level "rstF" true, .fire "b.step"]) ==
  kernelAfter (fun _ => [.level "rstF" true])

/-! ## Errors

A binding names a port of the enclosing module for each of the
sub-module's ports, a clock for a clock and a reset for a reset, and a
reset is read only through a level. -/

/-- `examples/bound.tuna` with `old` replaced by `new`, elaborated: its
error, `line:col: message`, or `ok`. -/
def errorWith (old new : String) : String :=
  match Design.parse (boundText.replace old new) with
  | .ok _ => "ok"
  | .error e => e.toString

#guard errorWith "inst a = counter() @(fast, rstF)" "inst a = counter() @(fast)" ==
  "47:24: a has 2 ports, c and r, and 1 is connected"
#guard errorWith "inst a = counter() @(fast, rstF)" "inst a = counter() @(fast, fast, rstF)" ==
  "47:24: a has 2 ports, c and r, and 3 are connected"
-- A reset where a clock is, an unknown port, a clock where a reset is.
#guard errorWith "inst a = counter() @(fast, rstF)" "inst a = counter() @(rstF, rstF)" ==
  "47:24: rstF is not a clock of this module; the clocks of this module are fast and slow"
#guard errorWith "inst a = counter() @(fast, rstF)" "inst a = counter() @(fast, nope)" ==
  "47:30: nope is not a reset of this module; the resets of this module are rstF and rstS"
#guard errorWith "inst a = counter() @(fast, rstF)" "inst a = counter() @(fast, slow)" ==
  "47:30: slow is not a reset of this module; the resets of this module are rstF and rstS"
-- A reset of another clock is the problem `boundResetMismatch`, not an error.
#guard (Design.parse (boundText.replace "inst a = counter() @(fast, rstF)"
    "inst a = counter() @(fast, rstS)")).toOption.map (·.problems) ==
  some [.boundResetMismatch [] "a" "r" "rstS"]
-- A reset is read through a level the module declares, of one of its own
-- reset ports: the top's resets are not the sub-module's.
#guard errorWith "  rule step @c when not(busy.asserted) =" "  rule step @c when not(r.asserted) =" ==
  "23:25: unknown instance r; the instances in scope are n, ticks and busy"
#guard errorWith "  reset busy = r" "  reset busy = rstF" ==
  "22:3: unknown reset rstF; the resets of this module are r"

/-! ## The printer -/

/-- The lines of the example printed. -/
def printedLines : List String := (bound?.map fun D => D.toString.splitOn "\n").getD []

-- An inline module with its ports and its binding, an extern with its.
#guard printedLines.contains "    module w @(p, q, rp : sync @p) : {"
#guard printedLines.contains "        value both : unit -> bits 16 @p } @(fast, fast, rstF)"
#guard printedLines.contains "        action add : bits 8 @c } @(slow, rstS)"
#guard printedLines.contains "      extern ticks = tick : { value count : unit -> bits 32 @c } @(c, r)"
#guard printedLines.contains "      reset busy = r"
-- A module without ports, and its binding, `@()`.
#guard ((Design.parse
    "design z\nmodule k() @() : {}\nmodule top @(clk) : {}\n  inst q = k() @()\n").toOption.map
    fun D => D.toString) ==
  some "design z\nmodule top @(clk) : {}\n  inst q =\n    module q @() : {} @()"

/-! ## The file -/

/-- Checks that `examples/bound.tuna` and `stimuli/bound.stim`, under the
two directories given, are `boundText` and `boundStim`, which the checks
above are about. -/
def main (args : List String) : IO UInt32 := do
  let [examples, stimuli] := args
    | IO.eprintln "usage: bound--bin <examples dir> <stimuli dir>"; return 2
  let mut failed := false
  for (path, want) in
      [(s!"{examples}/bound.tuna", boundText), (s!"{stimuli}/bound.stim", boundStim)] do
    if (← IO.FS.readFile path) != want then
      IO.eprintln s!"{path} is not the text Test/Bound.lean checks; copy it there"
      failed := true
    else IO.println s!"{path}: the text Test/Bound.lean checks"
  return if failed then 1 else 0
