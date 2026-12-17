-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Std.Data.HashMap
public import Std.Data.HashSet
public import Tuna.Backend.Expr
public import Tuna.Backend.Netlist
public import Tuna.Externs

/-!
# A SystemVerilog emitter

The compiled circuits of a flat design (`Design.compileWith`, by default
under `Flags.optimized`, as `Design.compile`) printed as one
SystemVerilog module, in two phases: the netlist, which has a semantics
and is proved, and its printing, whose expressions are trees proved to
mean their nodes and whose text, the formatting of those trees and the
scaffolding around them, is a thin syntactic layer like Kôika's own
(§6.5) that is not verified.

1. `Netlist.build` (`Tuna.Backend.Netlist`) hash-conses the typed circuits
   of every clock into one untyped netlist (`Node`, `Builder`): a node is
   a gate, a constant, a leaf read or an input, with its width and its
   operands' positions, and a structurally equal node is never added
   twice, so the copies that the tree representation of circuits makes
   are shared again. A clock's circuits are converted stage by stage
   (`addIn`), as the roots (the leaves' next states, the outputs, the
   rules' `fire`s) reach them: a `prev*` wire of a stage is the node of
   the wire of the previous stage's log, so the netlist has one node per
   named log wire, as the compiler's stages do. Within a stage, a circuit
   is looked up among those converted before (`withSeen`, by a hash of
   its top levels, comparing pointers first at every level) so that a
   subcircuit the compiler shares in memory is converted once, and the
   conversion takes time linear in the size of the circuits as they are
   in memory, not as trees. A few peephole rules apply as nodes are
   added: constant folding (with the IR's own operators), multiplexers
   with equal branches, Boolean multiplexers as gates, Kôika's §6.4 rules
   for a multiplexer in a branch of another (which the compiler cannot
   apply across stages, reading the previous log by name), and likewise
   `Mux(c, d, 0) | Mux(c', d, 0) → Mux(c ∨ c', d, 0)` for two writes of
   the same data in the scheduler's one-hot merge, slices of a
   concatenation (a memory's write port), shifts by zero and by constants
   of the width or more, absorption; a value of width 0 is the constant
   `0` of width 0, and is never printed. Its result (`Built`) is the
   nodes and their roots, without a name: what each leaf takes
   (`LeafRoot`, a register's reset already peeled off its next value),
   the outputs, each clock's `fire`s. What a node means is `Node.value`
   (`Tuna.Proofs.Netlist`), against which the conversion is proved in
   `Tuna.Proofs.NetlistBuild` and the rules in `Tuna.Proofs.NetlistRules`.
2. `emitBuilt` prints it, from the roots and the design alone, never the
   circuits. It chooses the wires and builds the trees (`plan`, a `Plan`):
   a gate or memory read reachable from the roots is a wire if it is a
   root, is used more than once, is read by a part-select or is an
   arithmetic shift, and inline otherwise, so that each wire's definition
   (`Expr.define`) and each root (`Expr.ofNode`) is an expression
   (`Expr`, `Tuna.Backend.Expr`) that unfolds its node down to the wires,
   the results of extern calls and the atoms, and means the node
   (`Tuna.Proofs.NetlistExpr`). It names the ports, the leaves and the
   wires (`fresh`), formats the trees (`Expr.print`: atoms as themselves,
   an operand in parentheses unless it is atomic), and scaffolds the
   registers, memories, instances and ports around them. Each rule's `fire` is a wire of its own,
   `<rule>_fired`, whatever it is (a constant `1'b1` for a rule that
   always fires), which nothing in the module needs to read: a reader and
   a testbench (`Tuna.Testbench`) see which rules a cycle fires.

The module has a port per clock and per reset, `<m>_arg`, `<m>_ret` and
`<m>_ok` per value method, `<m>_en`, `<m>_arg` and `<m>_ok` per action
method (`<m>_ok`: whether a call succeeds, if made), leaving out ports of
width 0. Registers are `logic` with their initial value and update in an
`always_ff` per clock and reset (an asynchronous reset is in the
sensitivity list); a memory is an unpacked array initialized in its
declaration (every entry) or in an `initial` block (one value, or the most
common value and the entries that differ, `Mem.Image.layout`), with its two
write ports in an `always` of its clock (port 1 last, so it wins; not an
`always_ff`, since the `initial` block writes it too) and its reads
combinational; an extern is an instance of a module named after it, with
ports `<m>_arg`/`<m>_ret` per value call (numbered `_0`, `_1`… when one
method is called with several arguments), `<m>_rdy_arg`/`<m>_rdy` per
query of whether an action call would be accepted, `<m>_en`/`<m>_arg`
per action method, and per clock port `clk`, connected to the design's
port of the clock, `rst`, the OR of the instance's synchronous reset ports
on that clock, and `arst`, the OR of its asynchronous ones (`1'b0` if
none), numbered `clk_0`, `rst_0`, `arst_0`, `clk_1`, … by the clock's
position among the instance's clock ports when it has several: the resets
that reach it, its reset ports (a tick of the reset's clock presents one,
`Module.commitExtern`, and an asynchronous one also reaches it at once,
`Design.asyncReset`; no other reset does), on ports named by what they carry and
not after the design's names, so that two instances of one extern on two
clocks are instances of one module (`resetDomains`). The emitter knows a port by
what it carries (`ExtPort`), which names it: an instance two of whose
ports would have one name, such as the arguments of a value method
`x_rdy` and of the readiness of an action method `x`, does not compile.
A childless node, such as the token of a flattened design's former
sub-module, has no state and no ports, and is not printed. Nor is a reset
level: a read of it is the design's port of its reset, which the
environment holds at the reset's level (the testbench, `Tuna.Testbench`).

**The library's externs.** An instance of a library extern (its name the
library's and its interface the library's on its clock, `Externs.findIn`,
as `tuna cpp` binds providers) is an instance of the library's module of
that name (`Extern.verilog`, `sv/tuna_externs.sv`), whose ports are fixed
(`libraryPorts`): `clk`, connected to the design's port of the instance's
clock, `rst` and `arst`, connected to the OR of the instance's
synchronous and of its asynchronous reset ports on that clock (`1'b0` if
there is none), the resets that reach the instance in the semantics
(`Module.reset`, `Module.commitExtern`), and per method the ports above without
numbers, every one connected: an input the design does not drive gets
`1'b0` (an enable) or `'0` (an argument), an output it does not read is
left unconnected. Since a module has one argument port per method, a
design that calls a value method of such an instance, or asks the
readiness of one of its action methods, with more than one argument does
not compile (`emit` says why), but for the readiness of an instance whose
actions accept every call (`Extern.alwaysReady`, a block RAM): that
module's readiness is `1'b1`, and the netlist the emitter prints has it as
the constant 1 (`printed`, `Built.specialize`), so that the rules fold the
`fire` of a rule that calls it under a condition, `~c | 1'b1`, to `1'b1`. With `withModules` (`tuna verilog
--externs`), the modules the design instantiates follow its own, so that
the text elaborates by itself.
-/

@[expose] public section

namespace Tuna.Verilog

open Std (HashMap HashSet)


/-! ## Names -/

/-- The reserved words of SystemVerilog, all 248 of IEEE 1800-2017, Annex B
(those of Verilog-2005 and SystemVerilog's own), which cannot be
identifiers; IEEE 1800-2023 reserves no others. -/
def keywords : List String :=
  ["accept_on", "alias", "always", "always_comb", "always_ff", "always_latch", "and", "assert",
   "assign", "assume", "automatic", "before", "begin", "bind", "bins", "binsof", "bit", "break",
   "buf", "bufif0", "bufif1", "byte", "case", "casex", "casez", "cell", "chandle", "checker",
   "class", "clocking", "cmos", "config", "const", "constraint", "context", "continue", "cover",
   "covergroup", "coverpoint", "cross", "deassign", "default", "defparam", "design", "disable",
   "dist", "do", "edge", "else", "end", "endcase", "endchecker", "endclass", "endclocking",
   "endconfig", "endfunction", "endgenerate", "endgroup", "endinterface", "endmodule",
   "endpackage", "endprimitive", "endprogram", "endproperty", "endsequence", "endspecify",
   "endtable", "endtask", "enum", "event", "eventually", "expect", "export", "extends", "extern",
   "final", "first_match", "for", "force", "foreach", "forever", "fork", "forkjoin", "function",
   "generate", "genvar", "global", "highz0", "highz1", "if", "iff", "ifnone", "ignore_bins",
   "illegal_bins", "implements", "implies", "import", "incdir", "include", "initial", "inout",
   "input", "inside", "instance", "int", "integer", "interconnect", "interface", "intersect",
   "join", "join_any", "join_none", "large", "let", "liblist", "library", "local", "localparam",
   "logic", "longint", "macromodule", "matches", "medium", "modport", "module", "nand", "negedge",
   "nettype", "new", "nexttime", "nmos", "nor", "noshowcancelled", "not", "notif0", "notif1",
   "null", "or", "output", "package", "packed", "parameter", "pmos", "posedge", "primitive",
   "priority", "program", "property", "protected", "pull0", "pull1", "pulldown", "pullup",
   "pulsestyle_ondetect", "pulsestyle_onevent", "pure", "rand", "randc", "randcase",
   "randsequence", "rcmos", "real", "realtime", "ref", "reg", "reject_on", "release", "repeat",
   "restrict", "return", "rnmos", "rpmos", "rtran", "rtranif0", "rtranif1", "s_always",
   "s_eventually", "s_nexttime", "s_until", "s_until_with", "scalared", "sequence", "shortint",
   "shortreal", "showcancelled", "signed", "small", "soft", "solve", "specify", "specparam",
   "static", "string", "strong", "strong0", "strong1", "struct", "super", "supply0", "supply1",
   "sync_accept_on", "sync_reject_on", "table", "tagged", "task", "this", "throughout", "time",
   "timeprecision", "timeunit", "tran", "tranif0", "tranif1", "tri", "tri0", "tri1", "triand",
   "trior", "trireg", "type", "typedef", "union", "unique", "unique0", "unsigned", "until",
   "until_with", "untyped", "use", "uwire", "var", "vectored", "virtual", "void", "wait",
   "wait_order", "wand", "weak", "weak0", "weak1", "while", "wildcard", "wire", "with", "within",
   "wor", "xnor", "xor"]

/-- `keywords`, to look a name up in. -/
def keywordSet : HashSet String := HashSet.ofList keywords

/-- A name as a SystemVerilog identifier: other characters than letters,
digits and `_` become `_`, a leading digit gets a `_` before it, and a
reserved word a `_` after it. -/
def sanitize (s : String) : String :=
  let s := String.ofList (s.toList.map fun c => if c.isAlphanum || c == '_' then c else '_')
  let s := if s.isEmpty || (s.toList.head?.map Char.isDigit).getD false then "_" ++ s else s
  if keywordSet.contains s then s ++ "_" else s

/-- The names taken so far in the module. -/
abbrev Names := HashSet String

/-- `base` as an identifier (`sanitize`), with `_1`, `_2`, … after it if
it is taken (`freshName`); the name, now taken. -/
def fresh (base : String) : StateM Names String := do
  let taken ← get
  let name := freshName (sanitize base) taken.contains taken.size
  set (taken.insert name)
  return name

/-- A fresh name (`fresh`) for each base, in order, with what it names. -/
def freshEach {α : Type} (xs : List (α × String)) : StateM Names (List (α × String)) :=
  xs.mapM fun (a, base) => return (a, ← fresh base)

/-- A fresh name for a port of `w` bits, from `base`; none if `w` is 0, for
a port of 0 bits is not printed. -/
def freshPort (w : Nat) (base : String) : StateM Names (Option String) :=
  if w = 0 then pure none else some <$> fresh base

/-- The names of a module's ports and leaves, the first the module takes,
so that those read as declared: of each clock and reset (`clocks`,
`resets`), with its name in the design; of each value method of `I`
(argument and result, none if of 0 bits, and `ok`) and action method
(enable, argument, `ok`); and of each leaf (`leaves`: its path, or none for
a childless node, which is not printed and takes no name, `""`). -/
def portNames (clocks resets : List String) (I : Interface) (leaves : List (Option String)) :
    StateM Names (List (String × String) × List (String × String) ×
      List (Option String × Option String × String) × List (String × Option String × String) ×
      List String) := do
  let clockPorts ← freshEach (clocks.map fun c => (c, c))
  let resetPorts ← freshEach (resets.map fun r => (r, r))
  let valuePorts ← I.values.mapM fun sig => do
    let arg ← freshPort sig.arg.width (sig.name ++ "_arg")
    let ret ← freshPort sig.ret.width (sig.name ++ "_ret")
    return (arg, ret, ← fresh (sig.name ++ "_ok"))
  let actionPorts ← I.actions.mapM fun sig => do
    let en ← fresh (sig.name ++ "_en")
    let arg ← freshPort sig.arg.width (sig.name ++ "_arg")
    return (en, arg, ← fresh (sig.name ++ "_ok"))
  let leafNames ← leaves.mapM fun
    | none => pure ""
    | some x => fresh x
  return (clockPorts, resetPorts, valuePorts, actionPorts, leafNames)

/-- The names of a module's wires, after those of its ports and leaves
(`portNames`), each from its base and with what it names: the inputs of
registers, memories and externs (`inputs`), the rules' `fire`s (`fires`),
the extern calls' results (`calls`) and the wires of no root (`others`);
then the variable of the loops that fill memories. -/
def wireNames {α β : Type} (inputs fires : List (α × String)) (calls : List (β × String))
    (others : List (Nat × String)) :
    StateM Names (List (α × String) × List (α × String) × List (β × String) ×
      List (Nat × String) × String) := do
  let inputNames ← freshEach inputs
  let fireNames ← freshEach fires
  let results ← freshEach calls
  let others ← freshEach others
  -- The variable of the loops that fill memories, which hides nothing.
  let loop ← fresh "a"
  return (inputNames, fireNames, results, others, loop)

/-! ## Printing -/

/-- A constant: `8'h2a`, `1'b1`. -/
def literal (w v : Nat) : String :=
  if w = 1 then s!"1'b{v % 2}" else s!"{w}'h{(BitVec.ofNat w v).toHex}"

/-- `[w-1:0] ` for a width above 1. -/
def range (w : Nat) : String := if w ≤ 1 then "" else s!"[{w - 1}:0] "

/-- What the printer needs to know about the leaves and ports: the name
of each leaf (a register, a memory or an extern instance), and of the port
for each input and reset. -/
structure Env where
  leafName : Nat → String
  inputArg : Nat → String
  inputEn : Nat → String
  inputActArg : Nat → String
  reset : String → String

/-- `s`, the text of `e`, as an operand: in parentheses unless `e` is
atomic (`Expr.atomic`). -/
def paren (e : Expr) (s : String) : String := if e.atomic then s else "(" ++ s ++ ")"

/-- Bits `hi` down to `lo` of `x`, of `n` bits: `x` itself if those are
all its bits, so that a 1-bit wire, a scalar, is never indexed. -/
def part (x : String) (n hi lo : Nat) : String :=
  if hi + 1 = n ∧ lo = 0 then x else if hi = lo then s!"{x}[{lo}]" else s!"{x}[{hi}:{lo}]"

/-- The text of an expression (`Plan`), the leaves, inputs and resets
named by `env` and the nodes read by name (`Expr.ref`) by `name`: a
constant, a leaf or a name as itself, a gate or a memory read as its
SystemVerilog, each operand in parentheses unless atomic. A part-select
(a truncation, a slice, a sign extension's sign, a bit at a constant
position) needs its operand to be a name, which the printer's choice of
wires (`partSelects`) makes it. -/
def Expr.print (env : Env) (name : Nat → String) : Expr → String
  | .const w v => if w = 0 then "1'b0 /* 0 bits */" else literal w v
  | .reg j _ => env.leafName j
  | .inputArg m _ => env.inputArg m
  | .inputEn m => env.inputEn m
  | .inputActArg m _ => env.inputActArg m
  | .inputReset rs => env.reset rs
  | .ref i _ => name i
  | .memRead j _ a =>
    if a.width = 0 then s!"{env.leafName j}[0]"
    else s!"{env.leafName j}[{paren a (a.print env name)}]"
  | .gate op w args =>
    match op, args with
    | .not, [a] => s!"~{paren a (a.print env name)}"
    | .zext, [a] =>
      let x := paren a (a.print env name)
      let n := a.width
      if w ≤ n then part x n (w - 1) 0 else s!"\{{literal (w - n) 0}, {x}}"
    | .sext, [a] =>
      let x := paren a (a.print env name)
      let n := a.width
      if w ≤ n then part x n (w - 1) 0
      else if n = 1 then s!"\{{w}\{{x}}}"
      else s!"\{\{{w - n}\{{x}[{n - 1}]}}, {x}}"
    | .slice lo, [a] =>
      let x := paren a (a.print env name)
      let n := a.width
      if lo + w ≤ n then part x n (lo + w - 1) lo
      else s!"\{{literal (lo + w - n) 0}, {part x n (n - 1) lo}}"
    | .repeat k, [a] => s!"\{{k}\{{paren a (a.print env name)}}}"
    | .and, [a, b] => s!"{paren a (a.print env name)} & {paren b (b.print env name)}"
    | .or, [a, b] => s!"{paren a (a.print env name)} | {paren b (b.print env name)}"
    | .xor, [a, b] => s!"{paren a (a.print env name)} ^ {paren b (b.print env name)}"
    | .add, [a, b] => s!"{paren a (a.print env name)} + {paren b (b.print env name)}"
    | .sub, [a, b] => s!"{paren a (a.print env name)} - {paren b (b.print env name)}"
    | .mul, [a, b] => s!"{paren a (a.print env name)} * {paren b (b.print env name)}"
    | .shl, [a, b] => s!"{paren a (a.print env name)} << {paren b (b.print env name)}"
    | .lshr, [a, b] => s!"{paren a (a.print env name)} >> {paren b (b.print env name)}"
    | .ashr, [a, b] => s!"$signed({paren a (a.print env name)}) >>> {paren b (b.print env name)}"
    | .concat, [a, b] => s!"\{{paren a (a.print env name)}, {paren b (b.print env name)}}"
    | .eq, [a, b] => s!"{paren a (a.print env name)} == {paren b (b.print env name)}"
    | .ult, [a, b] => s!"{paren a (a.print env name)} < {paren b (b.print env name)}"
    | .ule, [a, b] => s!"{paren a (a.print env name)} <= {paren b (b.print env name)}"
    | .slt, [a, b] =>
      s!"$signed({paren a (a.print env name)}) < $signed({paren b (b.print env name)})"
    | .sle, [a, b] =>
      s!"$signed({paren a (a.print env name)}) <= $signed({paren b (b.print env name)})"
    | .sel, [a, b] =>
      match b with
      | .const _ k =>
        if k < a.width then part (paren a (a.print env name)) a.width k k else "1'b0"
      | _ => s!"1'({paren a (a.print env name)} >> {paren b (b.print env name)})"
    | .mux, [c, t, e] =>
      s!"{paren c (c.print env name)} ? {paren t (t.print env name)} : {paren e (e.print env name)}"
    | _, _ => "/* malformed gate */"

/-- Whether a gate reads its operand with a part-select, which needs a
name, not an expression. -/
def partSelects (b : Builder) : Node → Bool
  | .gate .zext w [a] => w < b.width a
  | .gate .sext _ _ | .gate (.slice _) _ _ => true
  | .gate .sel _ [_, k] => (b.const? k).isSome
  | _ => false

/-- Whether a memory's write port, as (enable, address, data) nodes,
writes at all: its enable is not the constant 0, and its entries have bits
(a memory of 0-bit entries has no state; its data is the constant `0` of
width 0). A port that never writes is not printed, and its nodes are not
roots. -/
def portWrites (b : Builder) : Nat × Nat × Nat → Bool
  | (en, _, d) => b.const? en != some 0 && b.width d != 0

/-! ## The trees -/

/-- What a leaf takes, as `LeafRoot` has it, its nodes as expressions
(`Expr.ofNode`): a register's next value (without the reset), a memory's
write ports as (enable, address, data), an extern's action calls as
(enable, argument), one per action method. -/
inductive LeafExpr where
  | reg (next : Expr)
  | mem (ports : List (Expr × Expr × Expr))
  | extern (actions : List (Expr × Expr))
  | childless
  deriving Repr, Inhabited

/-- The expressions the module prints, for the netlist `B` (`plan`), before
any name is chosen: which nodes have a name of their own (`named`: the
wires, and the results of extern calls), each wire with its definition
(`Expr.define`), in netlist order, so each after the wires it reads, and
every root of `B` as the unfolding of its node (`Expr.ofNode`), in the
order and shape of `Built`'s: what each leaf takes (`LeafExpr`), per value
method its `ret` and `ok`, per action method its `ok`, per clock each
rule's `fire`, per derived reset its signal (`Built.derived`); and the
argument of each extern call the design reads, by the call's node. -/
structure Plan where
  named : Nat → Bool
  wires : List (Nat × Expr)
  leaves : List LeafExpr
  values : List (Option (Expr × Expr))
  actions : List (Option Expr)
  fires : List (List (String × Expr))
  calls : List (Nat × Expr)
  derived : List (String × Expr) := []

/-- The expressions of the netlist `B` (`Plan`), with the printer's choice
of wires. The roots that are printed are the outputs, the registers' next
values (of those that change), the write ports that write (`portWrites`),
the externs' enables and arguments, and the `fire`s; a node is used once
per root it is and per node that reads it, counted from the roots in one
pass from the end, since a node comes after its operands. A wire is a
gate or memory read that is used and is a root, is used more than once,
is read by a part-select (`partSelects`) or is an arithmetic shift (whose
`$signed` operand an enclosing unsigned expression would make unsigned,
its shift a logical one); leaves and constants read as themselves.
Every unfolding has fuel `B.nodes.size + 1`, more than the netlist's
depth. -/
def plan (B : Built) : Plan := Id.run do
  let b : Builder := { nodes := B.nodes }
  let size := b.nodes.size
  let leafRoots : List Nat := B.leaves.flatMap fun
    | .reg r => if r.changes then [r.next] else []
    | .mem m => (m.ports.filter (portWrites b)).flatMap fun (en, a, d) => [en, a, d]
    | .extern e => e.actions.flatMap fun (en, arg) => [en, arg]
    | .childless => []
  let rootNodes : List Nat :=
    B.values.flatMap (fun | some (ret, ok) => [ret, ok] | none => []) ++
    B.actions.filterMap id ++ leafRoots ++ B.clocks.flatMap (·.fires.map (·.2)) ++
    B.derived.map (·.2)
  let mut uses : Array Nat := Array.replicate size 0
  let mut selected : Array Bool := Array.replicate size false
  for i in rootNodes do
    uses := uses.modify i (· + 1)
  for k in List.range size do
    let i := size - 1 - k
    if uses[i]! > 0 then
      let node := b.get i
      for a in node.args do
        uses := uses.modify a (· + 1)
        if partSelects b node then selected := selected.set! a true
      if let .gate .ashr _ _ := node then selected := selected.set! i true
  let isLeaf (i : Nat) : Bool := match b.get i with
    | .gate .. | .memRead .. => false
    | _ => true
  let rooted : HashSet Nat := HashSet.ofList (rootNodes.filter (!isLeaf ·))
  let wires := (List.range size).filter fun i =>
    uses[i]! > 0 && !isLeaf i && (selected[i]! || uses[i]! > 1 || rooted.contains i)
  -- The extern calls whose results are read, each with its argument.
  let calls := (List.range size).filterMap fun i =>
    if uses[i]! > 0 then
      match b.get i with
      | .extValue _ _ _ a | .extReady _ _ a => some (i, a)
      | _ => none
    else none
  let wireSet : HashSet Nat := HashSet.ofList wires
  let callSet : HashSet Nat := HashSet.ofList (calls.map (·.1))
  let named (i : Nat) : Bool := wireSet.contains i || callSet.contains i
  let fuel := size + 1
  let ofNode := Expr.ofNode b named fuel
  return {
    named
    wires := wires.map fun i => (i, Expr.define b named fuel i)
    leaves := B.leaves.map fun
      | .reg r => .reg (ofNode r.next)
      | .mem m => .mem (m.ports.map fun (en, a, d) => (ofNode en, ofNode a, ofNode d))
      | .extern e => .extern (e.actions.map fun (en, arg) => (ofNode en, ofNode arg))
      | .childless => .childless
    values := B.values.map (·.map fun (ret, ok) => (ofNode ret, ofNode ok))
    actions := B.actions.map (·.map ofNode)
    fires := B.clocks.map (·.fires.map fun (rule, i) => (rule, ofNode i))
    calls := calls.map fun (i, a) => (i, ofNode a)
    derived := B.derived.map fun (d, i) => (d, ofNode i) }

/-! ## The module -/

/-- A root of the module: its node, which names its wire if it is one,
and its expression (`Plan`). -/
structure Root where
  node : Nat
  expr : Expr
  deriving Inhabited

/-- What a register does at a tick of its clock: its name, width, initial
value, clock, reset, its next value (without the reset) and whether it
changes at all. -/
structure RegPlan where
  name : String
  width : Nat
  init : Nat
  clock : String
  reset : Option String
  next : Root
  changes : Bool

/-- A memory: its name, widths, initial contents (`Mem.image`; none for a
memory of 0-bit entries, which has no state), clock and write ports as
(enable, address, data). -/
structure MemPlan where
  name : String
  addr : Nat
  data : Nat
  init : Option Mem.Image
  clock : String
  ports : List (Root × Root × Root)

/-- A port of an extern instance, by what it carries, which names it
(`ExtPort.name`): per clock port of the instance, the clock, `clk`, and
its reset ports on it, the OR of the synchronous ones, `rst`, and of the
asynchronous ones, `arst`, numbered by the clock's position among the
instance's clock ports (`clk_0`, `rst_0`, `arst_0`, `clk_1`,
…) when it has several (a library extern's has one); per value method `m`
called, `m_arg` and `m_ret`; per action method `m` whose readiness is
asked, `m_rdy_arg` and `m_rdy`; per action method `m`, `m_en` and `m_arg`.
The ports of a method's call are numbered by `k` (`m_arg_0`, `m_ret_0`, …)
when the method is called with several arguments, and not otherwise
(`none`). The emitter tells ports apart by these tags, never by their
names, so that the result of a value method `x_rdy` is on `x_rdy_ret`
and not taken for the readiness of an action method `x`; the library's
module and its instances name their ports by this one function, and two
ports of one name (the arguments of those two) are an error. No port is
named after the design's clocks or resets, so that two instances of one
extern on different clocks (`resetDomains`' `accum`) are instances of one
module. -/
inductive ExtPort where
  | clk (k : Option Nat)
  | rst (k : Option Nat)
  | arst (k : Option Nat)
  | valueArg (m : String) (k : Option Nat)
  | valueRet (m : String) (k : Option Nat)
  | readyArg (m : String) (k : Option Nat)
  | ready (m : String) (k : Option Nat)
  | en (m : String)
  | actionArg (m : String)
  deriving BEq, Hashable, Repr, Inhabited

/-- The name of a port: `clk`, `rst`, `arst`, `m_arg`, `m_ret`,
`m_rdy_arg`, `m_rdy`, numbered `_k` if `k` is given; `m_en` and `m_arg`.
Names are sanitized as the emitter's are. -/
def ExtPort.name : ExtPort → String
  | .clk k => numbered "clk" k
  | .rst k => numbered "rst" k
  | .arst k => numbered "arst" k
  | .valueArg m k => numbered (m ++ "_arg") k
  | .valueRet m k => numbered (m ++ "_ret") k
  | .readyArg m k => numbered (m ++ "_rdy_arg") k
  | .ready m k => numbered (m ++ "_rdy") k
  | .en m => sanitize (m ++ "_en")
  | .actionArg m => sanitize (m ++ "_arg")
where
  /-- `s`, then `_k` if `k` is given, sanitized. -/
  numbered (s : String) : Option Nat → String
    | none => sanitize s
    | some k => sanitize s!"{s}_{k}"

/-- What a port carries, as an error message says it. -/
def ExtPort.what : ExtPort → String
  | .clk k => "the clock" ++ ofClock k
  | .rst k => "the synchronous reset" ++ ofClock k
  | .arst k => "the asynchronous reset" ++ ofClock k
  | .valueArg m _ => s!"the argument of value method {m}"
  | .valueRet m _ => s!"the result of value method {m}"
  | .readyArg m _ => s!"the argument of the readiness of action method {m}"
  | .ready m _ => s!"the readiness of action method {m}"
  | .en m => s!"the enable of action method {m}"
  | .actionArg m => s!"the argument of action method {m}"
where
  /-- Which clock of the instance, if it has several. -/
  ofClock : Option Nat → String
    | none => ""
    | some k => s!" of its clock {k}"

/-- A port of the module of a library extern: what it carries (which
names it), whether it is an input, its width, and what an instance
connects to it when the design does not use it (`1'b0` to an enable,
`'0` to an argument, nothing to an output). -/
structure ModulePort where
  port : ExtPort
  input : Bool
  width : Nat
  idle : String
  deriving BEq, Repr, Inhabited

/-- The port's name (`ExtPort.name`). -/
def ModulePort.name (p : ModulePort) : String := p.port.name

/-- The ports of the module of a library extern at interface `I`, which the
emitter connects for an instance and `sv/tuna_externs.sv` declares, in
this order: `clk`, `rst` (synchronous) and `arst` (asynchronous), the
instance's clock and resets; per value method `m`, `m_arg` (unless `m`
takes unit) and `m_ret` (unless it returns unit); per action method `m`,
`m_rdy_arg` (unless it takes unit), `m_rdy`, `m_en` and `m_arg` (unless it
takes unit), none of them numbered. -/
def libraryPorts (I : Interface) : List ModulePort :=
  let input (p : ExtPort) (w : Nat) (idle : String) : List ModulePort :=
    if w = 0 then [] else [⟨p, true, w, idle⟩]
  let output (p : ExtPort) (w : Nat) : List ModulePort :=
    if w = 0 then [] else [⟨p, false, w, ""⟩]
  [⟨.clk none, true, 1, "1'b0"⟩, ⟨.rst none, true, 1, "1'b0"⟩, ⟨.arst none, true, 1, "1'b0"⟩] ++
    I.values.flatMap (fun s => input (.valueArg s.name none) s.arg.width "'0" ++
      output (.valueRet s.name none) s.ret.width) ++
    I.actions.flatMap fun s =>
      input (.readyArg s.name none) s.arg.width "'0" ++ output (.ready s.name none) 1 ++
        input (.en s.name) 1 "1'b0" ++ input (.actionArg s.name) s.arg.width "'0"

/-- The library's module of an instance of a library extern: the
extern's name, the port of the clock the instance is on (`Externs.findIn`),
the module's ports (`libraryPorts`), the parameters the instance sets
(`Extern.verilogParams`), and the image of its memory, if it keeps one that
an image initializes and has an image (`Extern.imageWidths`): the width of
its addresses and words and the entries, which `tuna images` writes to a
`$readmemh` file
(`imageFile`) that the module's `INIT_FILE` names. -/
structure LibraryModule where
  name : String
  clock : String
  ports : List ModulePort
  params : List (String × Nat) := []
  image : Option (Nat × Nat × List (Nat × Nat)) := none
  /-- Whether every action method accepts every call (`Extern.alwaysReady`):
  then the readiness the design asks of it is `1'b1`, whatever the
  argument, and not a port. -/
  alwaysReady : Bool := false

/-- The `$readmemh` file of the image of the library instance `inst` of
the module `design`, which `tuna images` writes and the instance's
`INIT_FILE` names: `design_inst.hex`, both names as the SystemVerilog
writes them, so that every instance's file is its own. -/
def imageFile (design inst : String) : String := s!"{design}_{inst}.hex"

/-- An extern instance: its name, the extern's name and its module's,
its clock ports, its reset ports (in port order, each with whether it is
asynchronous and its clock), all as the design's port names, its action
ports (the method's name,
enable, argument and argument width), and if it is an
instance of a library extern, the library's module. -/
structure ExternPlan where
  inst : String
  ext : String
  module : String
  clocks : List String
  resets : List (String × Bool × String)
  actions : List (String × Root × Root × Nat)
  library : Option LibraryModule := none

/-- The plans of a design's leaves. A childless node has nothing to
print. -/
inductive LeafPlan where
  | reg (p : RegPlan)
  | mem (p : MemPlan)
  | extern (p : ExternPlan)
  | childless

/-- The plan of leaf `l`, called `name`, its ports connected to the
design's by `σ` (`Body.binds`), from what it takes in the netlist
(`LeafRoot`, of `Netlist.build`) and those nodes' expressions (`LeafExpr`,
of `plan`), given the design's clocks `clocks`, the port names of clocks,
the expression of each reset that is 1 when it is asserted (its port, or
its complement for an active-low one), and the library of externs `lib`.
An extern's action method on a clock the design does not declare has an
argument of width 0, not connected. -/
def planLeaf (name : String) (σ : Binding) (clockName : String → String) (clocks : List String)
    (resetAsserted : String → String) (lib : List Externs.Extern) :
    {J : Interface} → Leaf J → LeafRoot → LeafExpr → LeafPlan
  | _, .reg r, .reg root, .reg next =>
    .reg ⟨name, r.ty.width, r.init.toNat, clockName (σ.clock r.clock), root.reset, ⟨root.next, next⟩,
      root.changes⟩
  | _, .mem m, .mem root, .mem ports =>
    let init := if m.data = 0 then none else some m.image
    let ports := root.ports.zip ports |>.map fun ((en, a, d), (en', a', d')) =>
      (⟨en, en'⟩, ⟨a, a'⟩, ⟨d, d'⟩)
    .mem ⟨name, m.addr, m.data, init, clockName (σ.clock m.clock), ports⟩
  | _, .extern e J args, .extern root, .extern xs =>
    let actions := (List.finRange J.actions.length).zip (root.actions.zip xs) |>.map
      fun (k, ((en, arg), (en', arg'))) => (J.actions[k].name, ⟨en, en'⟩, ⟨arg, arg'⟩,
        if clocks.contains (σ.clock J.actions[k].clock) then J.actions[k].arg.width else 0)
    -- The resets that reach the extern: its reset ports, connected to the
    -- design's (`Module.reset`, `Module.commitExtern`), each in its
    -- asserted form, whatever the polarity of the design's port: the
    -- extern's `rst` and `arst` are active high.
    let resets := J.resets.map fun d =>
      (resetAsserted (σ.reset d.name), d.kind == .async, clockName (σ.clock d.clock))
    let library : Option LibraryModule := (Externs.findIn lib e J).map fun (x, p, clk) =>
      { name := x.name, clock := clockName (σ.clock clk),
        ports := libraryPorts (x.iface (x.moduleParams p) clk J.resets), params := x.verilogParams p,
        alwaysReady := x.alwaysReady,
        image := (x.imageWidths p).bind fun (a, d) =>
          match args.lookup "image" with
          | some (.image es) => some (a, d, es)
          | _ => none }
    let module := match (Externs.findIn lib e J) with
      | some (x, _, _) => x.module
      | none => sanitize e
    .extern ⟨name, e, module, J.clocks.map (clockName ∘ σ.clock), resets, actions, library⟩
  | _, _, _, _ => .childless

/-- A call of a method of an extern instance whose result the design reads:
a value call, or a query of whether an action call would be accepted
(`ready`), of the instance's value or action method `m`, named `meth`,
with its argument's expression, its result's node, and the result's
width. -/
structure ExtCall where
  ready : Bool
  m : Nat
  meth : String
  arg : Expr
  result : Nat
  width : Nat

namespace ExtCall

/-- The call's method: whether it is an action method, and its position. -/
def method (c : ExtCall) : Bool × Nat := (c.ready, c.m)

/-- The port of the call's argument, numbered `k` (`ExtPort`). -/
def argPort (c : ExtCall) (k : Option Nat) : ExtPort :=
  if c.ready then .readyArg c.meth k else .valueArg c.meth k

/-- The port of the call's result, numbered `k`. -/
def resultPort (c : ExtCall) (k : Option Nat) : ExtPort :=
  if c.ready then .ready c.meth k else .valueRet c.meth k

end ExtCall

/-- What a leaf is in the module, for a testbench that reads it: a
register (its name and width; one of 0 bits has no declaration), a memory
(its name and widths; one of 0-bit entries has none), an extern instance or
a childless node, of which a testbench reads nothing. -/
inductive LeafName where
  | reg (name : String) (width : Nat)
  | mem (name : String) (addr data : Nat)
  | extern
  | childless
  deriving Repr, Inhabited

/-- A clock's schedule as the module computes it: each rule's `fire`
wire, `<rule>_fired`, in schedule order, with the rule's name, and the
positions of the value and action methods that the schedule calls. -/
structure ClockNames where
  clock : String
  fired : List (String × String)
  values : List Nat
  actions : List Nat
  deriving Repr, Inhabited

/-- An emitted module: its text, and the names the emitter chose, which a
testbench (`Tuna.Testbench`) drives and reads: the module's, the ports
of each clock and reset of the design, by name, of each value method
(argument, result, `ok`) and action method (enable, argument, `ok`), in
the interface's order, ports of 0 bits none; each leaf, by its name in
the design (its path); and each clock's schedule (`ClockNames`), in the
order the design declares the clocks. -/
structure Emitted where
  text : String
  module : String
  /-- The `$readmemh` files the module's library instances read, by name
  (`imageFile`): each with the widths of its addresses and words and its
  image. -/
  images : List (String × Nat × Nat × MemFile.Image) := []
  clocks : List (String × String)
  resets : List (String × String)
  values : List (Option String × Option String × String)
  actions : List (String × Option String × String)
  leaves : List (String × LeafName)
  schedules : List ClockNames
  deriving Inhabited

/-- The SystemVerilog module of a design whose top module is the flat
module `F`, printed from its netlist and the netlist's roots `B`
(`Netlist.build`), with the names it chose (`Emitted`), or why it cannot
be printed (`emit`). -/
def emitBuilt (D : Design) (F : FlatModule D.iface) (B : Built)
    (lib : List Externs.Extern := Externs.all) (withModules : Bool := false) :
    Except String Emitted := Id.run do
  let I := D.iface
  let n := F.S.length
  let clocks := D.clocks
  -- Names: ports first, then the leaves, so that those read as declared.
  -- A reset level takes no name: it is the port of its reset.
  let ((clockPorts, resetPorts, valuePorts, actionPorts, leafNames), taken) :=
    (portNames clocks (D.resets.map (·.name)) I ((List.finRange n).map fun j =>
      match (F.leaves j).kind with
      | .childless | .rst _ _ => none
      | _ => some F.S[j].1)).run {}
  -- A derived reset is a wire of the module, which carries its signal as
  -- a port of its polarity would, named after the leaves.
  let derived := F.body.derived
  let (derivedNames, taken) := (freshEach (derived.map fun d => (d.name, d.name))).run taken
  let clockName (c : String) : String := ((clockPorts.lookup c).getD (sanitize c))
  let resetName (rs : String) : String :=
    (resetPorts.lookup rs).getD ((derivedNames.lookup rs).getD (sanitize rs))
  -- Whether the design's reset `rs`, a port or a derived reset, is active
  -- low, and the expression that is 1 when it is asserted: its port or
  -- wire, or the complement for an active-low one (`Polarity`).
  let isLow (rs : String) : Bool :=
    D.resets.any (fun d => d.name == rs && d.polarity == .low) ||
      derived.any fun d => d.name == rs && d.polarity == .low
  let isAsync (rs : String) : Bool :=
    D.isAsync rs || derived.any fun d => d.name == rs && d.kind == .async
  let resetAsserted (rs : String) : String :=
    if isLow rs then "~" ++ resetName rs else resetName rs
  let levels : List (Option String) := (List.finRange n).map fun j =>
    match (F.leaves j).kind with
    | .rst rs _ => some ((F.body.binds j).reset rs)
    | _ => none
  -- A reset level reads as whether its reset is asserted: the reset's
  -- port in the port's polarity.
  let leafName (j : Nat) : String := match levels[j]? with
    | some (some rs) => resetAsserted rs
    | _ => leafNames[j]?.getD s!"leaf{j}"
  let b : Builder := { nodes := B.nodes }
  -- The trees, and which nodes are wires (`plan`).
  let P := plan B
  let plans : List LeafPlan := (List.finRange n).zip (B.leaves.zip P.leaves) |>.map
    fun (j, root, x) =>
      planLeaf (leafName j.val) (F.body.binds j) clockName clocks resetAsserted lib (F.leaves j) root x
  let values := B.values
  let actions := B.actions
  -- Roots, with the name each gives its node if it is a wire: the
  -- outputs, then the registers', memories' and externs' inputs.
  let mut roots : Array (Root × String) := #[]
  for m in List.finRange I.values.length do
    match values[m.val]?.join, P.values[m.val]?.join, valuePorts[m.val]? with
    | some (ret, ok), some (retE, okE), some (_, retPort, okPort) =>
      if let some p := retPort then roots := roots.push (⟨ret, retE⟩, p)
      roots := roots.push (⟨ok, okE⟩, okPort)
    | _, _, _ => pure ()
  for m in List.finRange I.actions.length do
    match actions[m.val]?.join, P.actions[m.val]?.join, actionPorts[m.val]? with
    | some ok, some okE, some (_, _, okPort) => roots := roots.push (⟨ok, okE⟩, okPort)
    | _, _, _ => pure ()
  let outputs : HashSet String := roots.foldl (fun os (_, port) => os.insert port) {}
  -- The registers', memories' and externs' inputs, each with the name of
  -- its wire before it is made fresh: a register's next value, the enable,
  -- address and data of a memory's port that writes, an extern's enable
  -- and argument per action method. These are `plan`'s roots.
  let inputs : List (Root × String) := plans.flatMap fun
    | .reg p => if p.changes then [(p.next, p.name ++ "_next")] else []
    | .mem p =>
      -- A port that never writes needs no wires, nor does a memory of
      -- 0-bit entries, which has no state.
      (List.range p.ports.length).zip p.ports |>.flatMap fun (k, (en, a, d)) =>
        if !portWrites b (en.node, a.node, d.node) then []
        else [(en, p.name ++ s!"_we{k}"), (a, p.name ++ s!"_wa{k}"), (d, p.name ++ s!"_wd{k}")]
    | .extern p => p.actions.flatMap fun (meth, en, arg, _) =>
      [(en, p.inst ++ "_" ++ meth ++ "_en"), (arg, p.inst ++ "_" ++ meth ++ "_arg")]
    | .childless => []
  -- Each rule's `fire`, named `<rule>_fired` before it is made fresh: not
  -- read by anything outside the module, but what a testbench shows of a
  -- tick, and what a reader looks for first.
  let fireRoots : List (Root × String) := (B.clocks.zip P.fires).flatMap fun (cr, xs) =>
    cr.fires.zip xs |>.map fun ((name, i), (_, x)) => (⟨i, x⟩, name ++ "_fired")
  -- Each derived reset's signal, named by its wire.
  let derivedRoots : List (Root × String) := (B.derived.zip P.derived).filterMap
    fun ((d, i), (_, e)) => (derivedNames.lookup d).map fun w => (⟨i, e⟩, w)
  let rootNodes := roots.toList.map (·.1.node) ++ inputs.map (·.1.node) ++
    fireRoots.map (·.1.node) ++ derivedRoots.map (·.1.node)
  -- The calls of each extern instance whose results are read. The readiness
  -- of an instance of a library extern that accepts every call is 1 (its
  -- module's `m_rdy` is `1'b1` whatever `m_rdy_arg`), so it is no call: the
  -- design may ask it of any number of arguments.
  let alwaysReady (j : Nat) : Bool := match plans[j]? with
    | some (.extern e) => e.library.any (·.alwaysReady)
    | _ => false
  let mut extCalls : Array (Array ExtCall) := Array.replicate n #[]
  let mut readyNodes : Array Nat := #[]
  for (i, arg) in P.calls do
    match b.get i with
    | .extValue j m w _ =>
      let meth := (F.S[j]?.bind fun s => s.2.values[m]?.map (·.name)).getD s!"value{m}"
      extCalls := extCalls.modify j (·.push ⟨false, m, meth, arg, i, w⟩)
    | .extReady j m _ =>
      if alwaysReady j then readyNodes := readyNodes.push i
      else
        let meth := (F.S[j]?.bind fun s => s.2.actions[m]?.map (·.name)).getD s!"action{m}"
        extCalls := extCalls.modify j (·.push ⟨true, m, meth, arg, i, 1⟩)
    | _ => pure ()
  -- Each call with its number among those of its method, if it has
  -- several: its ports are numbered.
  let numbered : Array (List (ExtCall × Option Nat)) := extCalls.map fun calls =>
    let counts : HashMap (Bool × Nat) Nat :=
      calls.foldl (fun counts c => counts.alter c.method fun k => some (k.getD 0 + 1)) {}
    (calls.foldl (fun (acc : Array (ExtCall × Option Nat) × HashMap (Bool × Nat) Nat) c =>
      let k := acc.2.getD c.method 0
      (acc.1.push (c, if counts.getD c.method 0 = 1 then none else some k),
        acc.2.insert c.method (k + 1))) (#[], {})).1.toList
  -- The ports of an instance, each with what it is connected to: an
  -- expression (an argument, a result's wire, an enable) or text. Per clock
  -- port of the instance, `clk` is the design's port of the clock, `rst` the
  -- OR of the instance's synchronous reset ports on that clock and
  -- `arst` of the asynchronous ones (`1'b0` if none), numbered if the
  -- instance has several clocks. An instance of a library extern connects
  -- every port of the library's module, in its order, those the design
  -- does not use idle: an action never called has a constant enable of 0
  -- and an idle argument.
  let isOff (e : Expr) : Bool := e matches .const _ 0
  let connections (j : Nat) (e : ExternPlan) : List (ExtPort × (Expr ⊕ String)) :=
    let calls := (numbered[j]?.getD []).flatMap fun (c, k) =>
      (if c.arg.width = 0 then [] else [(c.argPort k, .inl c.arg)]) ++
        [(c.resultPort k, .inl (.ref c.result c.width))]
    let anyOf (rs : List String) : String := match rs with
      | [] => "1'b0"
      | rs => " | ".intercalate rs
    let clockPorts (clocks : List String) : List (ExtPort × (Expr ⊕ String)) :=
      (List.range clocks.length).zip clocks |>.flatMap fun (i, c) =>
        let k := if clocks.length = 1 then none else some i
        let resets (async : Bool) : String :=
          anyOf (e.resets.filterMap fun (r : String × Bool × String) =>
            if r.2.1 == async && r.2.2 == c then some r.1 else none)
        [(.clk k, .inr c), (.rst k, .inr (resets false)), (.arst k, .inr (resets true))]
    match e.library with
    | none =>
      clockPorts e.clocks ++ calls ++
        e.actions.flatMap fun (meth, en, arg, w) =>
          [(.en meth, .inl en.expr)] ++ (if w = 0 then [] else [(.actionArg meth, .inl arg.expr)])
    | some m =>
      let given : List (ExtPort × (Expr ⊕ String)) :=
        clockPorts [m.clock] ++ calls ++
          e.actions.flatMap fun (meth, en, arg, w) =>
            [(.en meth, .inl en.expr)] ++
              (if w = 0 || isOff en.expr then [] else [(.actionArg meth, .inl arg.expr)])
      m.ports.map fun p => (p.port, (given.lookup p.port).getD (.inr p.idle))
  -- An instance of a library extern is one of the library's module, which
  -- has one argument port per method: a method called, or a readiness
  -- asked, with several arguments cannot be connected to it. And no
  -- instance can have two ports of one name, as the ports of a value
  -- method `x_rdy` and of the readiness of an action method `x` would be
  -- if both take an argument.
  let mut errors : Array String := #[]
  for (j, plan) in (List.range n).zip plans do
    if let .extern e := plan then
      let inst (ext : String) : String :=
        Externs.instanceName ((F.S[j]?.map (·.1)).getD e.inst |>.splitOn ".") ext
      if let some x := e.library then
        -- The first call of each method called with several arguments.
        for (c, k) in numbered[j]! do
          if k == some 0 then
            let several := (numbered[j]!.filter (·.1.method == c.method)).length
            let what := if c.ready
              then s!"asks whether {c.meth} would accept {several} different arguments"
              else s!"calls {c.meth} with {several} different arguments"
            errors := errors.push
              (s!"{inst x.name} {what}, and the library's module {e.module} has one port " ++
                s!"{(c.argPort none).name} for them")
      -- The first port whose name an earlier one has.
      let ports := (connections j e).map (·.1)
      let mut names : HashSet String := {}
      let mut clash : Option String := none
      for p in ports do
        if names.contains p.name then
          clash := some p.name
          break
        names := names.insert p.name
      if let some name := clash then
        let whats := (ports.filter (·.name == name)).map ExtPort.what
        errors := errors.push
          s!"{inst e.ext} would have two ports named {name}: {" and ".intercalate whats}"
  if !errors.isEmpty then return .error ("; ".intercalate errors.toList)
  -- The wires (`plan`) whose node is not a root's, which read as
  -- themselves: leaves and constants are no wires.
  let isLeaf (i : Nat) : Bool := match b.get i with
    | .gate .. | .memRead .. => false
    | _ => true
  let rooted : HashSet Nat := HashSet.ofList (rootNodes.filter (!isLeaf ·))
  -- The names of wires (`wireNames`), after those of the ports and leaves:
  -- the inputs', the `fire`s', a wire per extern call's result, then `n<k>` for
  -- the wires of no root.
  let calls := (List.range n).flatMap fun j =>
    numbered[j]!.map fun (c, k) => (c, leafName j ++ "_" ++ (c.resultPort k).name)
  -- The wires in the order the module declares them: those of the derived
  -- resets' signals and of the nodes they read, first, then the others,
  -- each part in netlist order, so each wire after those it reads. A wire
  -- that reads a derived reset by its name, a reset's input, is none of the
  -- first, since a signal reads no reset (`Verilog.derivedSignal`), so it
  -- comes after the wire that defines it, wherever `buildAll` put the
  -- signals' nodes.
  let derivedReads : Array Bool := (List.range b.nodes.size).foldr
    (fun i (marked : Array Bool) =>
      if marked[i]! then (b.get i).args.foldl (fun m a => m.set! a true) marked else marked)
    (B.derived.foldl (fun m (_, i) => m.set! i true) (Array.replicate b.nodes.size false))
  let wires := P.wires.filter (derivedReads[·.1]!) ++ P.wires.filter (!derivedReads[·.1]!)
  let unrooted := (wires.filter (!rooted.contains ·.1)).mapIdx fun k (i, _) => (i, s!"n{k}")
  let (inputNames, fireNames, results, others, loop) :=
    (wireNames inputs fireRoots calls unrooted).run' taken
  -- An extern call's result is a wire of the instance; an always-ready
  -- library extern's readiness is `1'b1`.
  let extResults : HashMap Nat String :=
    HashMap.ofList (results.map (fun (c, w) => (c.result, w)) ++
      readyNodes.toList.map (·, "1'b1"))
  let extDecls := results.map fun (c, w) => s!"  wire {range c.width}{w};"
  -- A wire of a root has the root's name (the first root's, if several
  -- give it one).
  let nodeNames : HashMap Nat String :=
    ((roots.toList ++ derivedRoots ++ inputNames ++ fireNames).foldl
      (fun (names : HashMap Nat String) ((r : Root), name) =>
        if isLeaf r.node || names.contains r.node then names else names.insert r.node name)
      {}).insertMany others
  let env : Env :=
    { leafName := leafName
      inputArg := fun m => ((valuePorts[m]?.bind (·.1)).getD s!"value{m}_arg")
      inputEn := fun m => ((actionPorts[m]?.map (·.1)).getD s!"action{m}_en")
      inputActArg := fun m => ((actionPorts[m]?.bind (·.2.1)).getD s!"action{m}_arg")
      reset := resetAsserted }
  -- The name of each node that has one (`P.named`): its wire's, or its
  -- extern call's result.
  let name (i : Nat) : String := match nodeNames[i]? with
    | some w => w
    | none => (extResults[i]?).getD s!"ext{i}"
  -- An expression where it is read: in parentheses unless atomic.
  let ref (e : Expr) : String := paren e (e.print env name)
  -- Ports.
  let ports :=
    (clockPorts.map fun (_, c) => s!"input logic {c}") ++
    (resetPorts.map fun (_, r) => s!"input logic {r}") ++
    ((List.finRange I.values.length).zip valuePorts |>.flatMap fun (m, (arg, ret, ok)) =>
      (arg.map (fun a => [s!"input logic {range I.values[m].arg.width}{a}"])).getD [] ++
      (ret.map (fun r => [s!"output logic {range I.values[m].ret.width}{r}"])).getD [] ++
      [s!"output logic {ok}"]) ++
    ((List.finRange I.actions.length).zip actionPorts |>.flatMap fun (m, (en, arg, ok)) =>
      [s!"input logic {en}"] ++
      (arg.map (fun a => [s!"input logic {range I.actions[m].arg.width}{a}"])).getD [] ++
      [s!"output logic {ok}"])
  -- The module's name, unless an extern instantiated in it has that name.
  let externModules := plans.filterMap fun
    | .extern e => some e.module
    | _ => none
  let moduleName := if externModules.contains (sanitize D.name) then sanitize D.name ++ "_top"
    else sanitize D.name
  let header :=
    [s!"// The design {D.name}, compiled by Tuna. One tick of a clock is one rising edge.",
     s!"module {moduleName} ("] ++
    (match ports with
     | [] => []
     | _ => [",\n".intercalate (ports.map ("  " ++ ·))]) ++
    [");"]
  -- State, with its initial values. A register's is its declaration's
  -- initializer. A memory's are every entry, in an assignment pattern of
  -- its declaration, eight items a line; or, when fewer, an `initial`
  -- block that fills it with one value, the most common, and then writes
  -- the entries that differ, by address, four a line. The memory's write
  -- ports are then in an `always`, not an `always_ff`, whose variables no
  -- other process may write (IEEE 1800 §9.2.2.4); not `'{default: v, 3:
  -- x}`, which Yosys does not read.
  let state := plans.flatMap fun
    | .reg r =>
      if r.width = 0 then [s!"  // {r.name}: 0 bits, no state"]
      else [s!"  logic {range r.width}{r.name} = {literal r.width r.init};"]
    | .mem m =>
      let decl := s!"  logic {range m.data}{m.name} [0:{2 ^ m.addr - 1}]"
      let pattern (items : List String) : List String :=
        if items.length ≤ 8 then [decl ++ " = '{" ++ ", ".intercalate items ++ "};"]
        else
          let rows := (chunks 8 items).map fun row => "    " ++ ", ".intercalate row
          [decl ++ " = '{"] ++ [",\n".intercalate rows] ++ ["  };"]
      let fill (d : Nat) : String :=
        s!"for (int {loop} = 0; {loop} < {2 ^ m.addr}; {loop}++) {m.name}[{loop}] = " ++
          s!"{literal m.data d};"
      match m.init.map (·.layout) with
      | none => [s!"  // {m.name}: 0 bits, no state"]
      | some (.fill d) => [decl ++ ";", s!"  initial {fill d}"]
      | some (.dense entries) => pattern (entries.toList.map (literal m.data))
      | some (.sparse d exceptions) =>
        let writes := exceptions.toList.map fun (a, v) => s!"{m.name}[{a}] = {literal m.data v};"
        [decl ++ ";", "  initial begin", "    " ++ fill d] ++
          (chunks 4 writes).map (fun row => "    " ++ " ".intercalate row) ++ ["  end"]
    | _ => []
  -- Wires, in the order of `wires`, each after its operands.
  let wireDecls := wires.map fun (i, x) =>
    let w := (nodeNames[i]?).getD s!"n{i}"
    if outputs.contains w then s!"  assign {w} = {x.print env name};"
    else s!"  wire {range x.width}{w} = {x.print env name};"
  -- A derived reset's wire, if its signal is no wire of that name (a
  -- leaf, a constant, or a node another root names): before the logic
  -- when it reads a leaf, a constant or an output port, else declared
  -- there and assigned after the wire it reads, which comes first.
  let derivedAliases := derivedRoots.filter fun (r, w) => nodeNames[r.node]? != some w
  let early (r : Root) : Bool := match nodeNames[r.node]? with
    | none => true
    | some w => outputs.contains w
  let derivedFirst := derivedAliases.map fun (r, w) =>
    if early r then s!"  wire {w} = {ref r.expr};" else s!"  wire {w};"
  let derivedAfter := derivedAliases.filterMap fun (r, w) =>
    if early r then none else some s!"  assign {w} = {ref r.expr};"
  -- Outputs that are not wires: leaves and constants.
  let outAssigns := roots.toList.filterMap fun (r, port) =>
    if nodeNames[r.node]? == some port then none else some s!"  assign {port} = {ref r.expr};"
  -- Fire wires whose node is not a wire of that name: a constant, a leaf,
  -- or a node another root names.
  let fireAssigns := fireNames.filterMap fun (r, name) =>
    if nodeNames[r.node]? == some name then none else some s!"  wire {name} = {ref r.expr};"
  -- Unused outputs: methods not in any schedule.
  let unscheduled :=
    ((List.finRange I.values.length).zip valuePorts |>.flatMap fun (m, (_, ret, ok)) =>
      if (values[m.val]?.join).isSome then []
      else (ret.map (fun r => [s!"  assign {r} = '0;  // not in any schedule"])).getD [] ++
        [s!"  assign {ok} = 1'b0;  // not in any schedule"]) ++
    ((List.finRange I.actions.length).zip actionPorts |>.flatMap fun (m, (_, _, ok)) =>
      if (actions[m.val]?.join).isSome then []
      else [s!"  assign {ok} = 1'b0;  // not in any schedule"])
  -- Extern instances.
  let instances := (List.range n).zip plans |>.flatMap fun (j, plan) =>
    match plan with
    | .extern e =>
      let conns := (connections j e).map fun (port, x) =>
        let to := match x with
          | .inl x => ref x
          | .inr t => t
        s!"    .{port.name}({to})"
      -- A library module's parameters, and the file of its image.
      let params := ((e.library.map (·.params)).getD []).map (fun (k, v) => s!".{k}({v})") ++
        match e.library.bind (·.image) with
        | some _ => [s!".INIT_FILE(\"{imageFile moduleName e.inst}\")"]
        | none => []
      let head := match params with
        | [] => s!"  {e.module} {e.inst} ("
        | ps => s!"  {e.module} #({", ".intercalate ps}) {e.inst} ("
      [head] ++ [",\n".intercalate conns] ++ ["  );"]
    | _ => []
  -- The images of the library instances that have one, by the file their
  -- module reads.
  let images := plans.filterMap fun
    | .extern e => (e.library.bind (·.image)).map fun (a, d, es) =>
      (imageFile moduleName e.inst, a, d, MemFile.normalize es)
    | _ => none
  -- Registers: one `always_ff` per clock and reset.
  let regPlans := plans.filterMap fun
    | .reg r => if r.width = 0 || (!r.changes && r.reset.isNone) then none else some r
    | _ => none
  let groups := (regPlans.map fun r => (r.clock, r.reset)).eraseDups
  let regBlocks := groups.flatMap fun (clk, reset) =>
    let regs := regPlans.filter fun r => r.clock == clk && r.reset == reset
    let updates := regs.filterMap fun r =>
      if r.changes then some s!"{r.name} <= {ref r.next.expr};" else none
    match reset with
    | none =>
      match updates with
      | [u] => [s!"  always_ff @(posedge {clk}) {u}"]
      | us => [s!"  always_ff @(posedge {clk}) begin"] ++ us.map ("    " ++ ·) ++ ["  end"]
    | some rs =>
      -- The reset's port, its edge and its test in the port's polarity:
      -- `posedge rst` and `if (rst)`, or `negedge rst_n` and `if (!rst_n)`.
      let rport := resetName rs
      let (edge, test) := if isLow rs then ("negedge", s!"!{rport}") else ("posedge", rport)
      let sens := if isAsync rs then s!"posedge {clk} or {edge} {rport}" else s!"posedge {clk}"
      let resets := regs.map fun r => s!"{r.name} <= {literal r.width r.init};"
      let head := s!"  always_ff @({sens})"
      match resets, updates with
      | [r], [] => [head, s!"    if ({test}) {r}"]
      | [r], [u] => [head, s!"    if ({test}) {r}", s!"    else {u}"]
      | rs, [] => [head, s!"    if ({test}) begin"] ++ rs.map ("      " ++ ·) ++ ["    end"]
      | rs, us =>
        [head, s!"    if ({test}) begin"] ++ rs.map ("      " ++ ·) ++ ["    end else begin"] ++
          us.map ("      " ++ ·) ++ ["    end"]
  -- Memories: their write ports, port 1 last, in an `always`, since an
  -- `initial` block may give the memory its initial contents.
  let memBlocks := plans.flatMap fun
    | .mem m =>
      if m.data = 0 then []
      else
        let index (a : Expr) : String := if a.width = 0 then "0" else ref a
        let writes := m.ports.filterMap fun (en, a, d) =>
          match en.expr with
          | .const _ 0 => none
          | .const _ _ => some s!"{m.name}[{index a.expr}] <= {ref d.expr};"
          | e => some s!"if ({ref e}) {m.name}[{index a.expr}] <= {ref d.expr};"
        match writes with
        | [] => []
        | [w] => [s!"  always @(posedge {m.clock}) {w}"]
        | ws => [s!"  always @(posedge {m.clock}) begin"] ++ ws.map ("    " ++ ·) ++ ["  end"]
    | _ => []
  let part (title : String) (body : List String) : List String :=
    if body.isEmpty then [] else ["", s!"  // {title}"] ++ body
  -- The library's modules the design instantiates, in the library's order.
  let modules := if !withModules then []
    else lib.filter fun x => plans.any fun
      | .extern e => (e.library.map (·.name)) == some x.name
      | _ => false
  let appended := match modules with
    | [] => ""
    | ms => "\n// The library's modules that the design instantiates (sv/tuna_externs.sv).\n" ++
        String.join (ms.map ("\n" ++ ·.verilog))
  -- An extern's results are declared before the logic that reads them,
  -- its instance after the logic that drives it.
  let text := joinLines (header ++ part "State" state ++ part "Extern results" extDecls ++
    part "Logic" (derivedFirst ++ wireDecls ++ derivedAfter ++ outAssigns ++ fireAssigns ++
      unscheduled) ++
    part "Externs" instances ++ part "Updates" (regBlocks ++ memBlocks) ++ ["endmodule"]) ++
    appended
  -- The fire wires' names, clock by clock, as `fireRoots` lists them.
  let (clockNames, _) := B.clocks.foldl
    (fun (acc : Array ClockNames × List (Root × String)) cr =>
      let (mine, rest) := (acc.2.take cr.fires.length, acc.2.drop cr.fires.length)
      (acc.1.push ⟨cr.clock, cr.fires.zip mine |>.map fun ((rule, _), (_, w)) => (rule, w),
        cr.values, cr.actions⟩, rest))
    (#[], fireNames)
  return .ok
    { text, module := moduleName, images, clocks := clockPorts, resets := resetPorts
      values := valuePorts, actions := actionPorts
      leaves := (List.finRange n).map fun j => (F.S[j].1, match plans[j.val]? with
        | some (LeafPlan.reg r) => LeafName.reg r.name r.width
        | some (LeafPlan.mem m) => LeafName.mem m.name m.addr m.data
        | some (LeafPlan.extern _) => LeafName.extern
        | _ => LeafName.childless)
      schedules := clockNames.toList }

/-- Whether action `k` of leaf `j` of `F` is one of an instance of an
extern of `lib` whose actions accept every call (`Extern.alwaysReady`),
which the printed module binds to the library's module, whose readiness
is `1'b1`. -/
def readyIn (lib : List Externs.Extern) {I : Interface} (F : FlatModule I) (j k : Nat) : Bool :=
  if h : j < F.S.length then
    match (F.leaves ⟨j, h⟩).kind with
    | .extern e J _ => k < J.actions.length && (Externs.findIn lib e J).any (·.1.alwaysReady)
    | _ => false
  else false

/-- The netlist the emitter prints for the externs of `lib`: `buildAll`'s,
with the readiness of the instances whose actions accept every call the
constant 1 (`Built.specialize`, `readyIn`). -/
def printed (D : Design) (C : Compiled D) (lib : List Externs.Extern := Externs.all) : Built :=
  (buildAll D C).specialize (readyIn lib C.flat)

/-- The SystemVerilog module of a compiled design (see the module's
documentation): its netlist (`printed`: `buildAll`'s, with the readiness
of the instances of `lib`'s externs that accept every call the constant 1)
printed (`emitBuilt`), its
instances of the externs of `lib` bound to their modules, followed by
those modules if `withModules`, with the names it chose (`Emitted`); or
why it cannot be printed: a memory larger than the backends support
(`Mem.unsupported?`, the C++ simulator's message), a method of an
instance of a library extern called with several arguments, or an
extern instance that would have two ports of one name (`ExtPort`). -/
def emit (D : Design) (C : Compiled D) (lib : List Externs.Extern := Externs.all)
    (withModules : Bool := false) : Except String Emitted :=
  -- A memory too large for the backends, in scope order, with the message
  -- of the C++ simulator (`Design.unsupported`); its contents are not
  -- enumerated, nor is the netlist built.
  let tooLarge := D.unsupported
  if !tooLarge.isEmpty then .error ("; ".intercalate tooLarge)
  else emitBuilt D C.flat (printed D C lib) lib withModules

end Tuna.Verilog

/-- The design as a SystemVerilog module (`Tuna.Verilog.emit`), its
instances of the externs of `lib` (by default the library, `Externs.all`)
instances of their modules, followed by those modules if `withModules`;
or why it does not compile: its top module is not flat, it has a memory
larger than the backends support, it calls a method of an instance of a
library extern with several arguments, or an extern instance of it would
have two ports of one name. The circuits are compiled under the flags
`f`: by default every optimization (`Flags.optimized`, as
`Design.compile`), which leaves out the checks between conflict-free
rules, merges a port's writes one-hot and folds a rule's own write flag
out of its checks; `Flags.plain` is Kôika's compiler as it was
(`tuna verilog --no-opt`). -/
def Tuna.Design.toVerilog (D : Tuna.Design) (lib : List Tuna.Externs.Extern := Tuna.Externs.all)
    (withModules : Bool := false) (f : Tuna.Flags := .optimized) :
    Except String String :=
  match D.compileWith f with
  | none => .error Tuna.Design.notFlatMessage
  | some C => (Tuna.Verilog.emit D C lib withModules).map (·.text)

/-- `Design.toVerilog` with the names the emitter chose (`Verilog.Emitted`),
for a testbench, under the same flags. -/
def Tuna.Design.emitVerilog (D : Tuna.Design) (lib : List Tuna.Externs.Extern := Tuna.Externs.all)
    (withModules : Bool := false) (f : Tuna.Flags := .optimized) :
    Except String Tuna.Verilog.Emitted :=
  match D.compileWith f with
  | none => .error Tuna.Design.notFlatMessage
  | some C => Tuna.Verilog.emit D C lib withModules
