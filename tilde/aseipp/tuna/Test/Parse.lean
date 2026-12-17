-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
-- Lets `#guard` parse, elaborate and run designs while this module
-- elaborates.
meta import Tuna.Driver

/-!
# The parser and the elaborator

The concrete syntax read back: every example, printed, parses and
elaborates to a design that prints the same and behaves the same, flattened
or not; so does a design made of the corner cases of the printer (types
written where the parser could not infer them, statements inside
expressions, the layouts of `if`, memories' contents, externs under another
name, resets, inputs and outputs). Then what the layout rules make of text
written by hand, the errors with their messages, and the driver on design
files.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Driver

/-! ## Round trips -/

/-- The design printed, then parsed and elaborated. -/
def reparse (D : Design) : Except Surface.Error Design := Design.parse D.toString

/-- What the driver says of a design under an oracle, as far as it can be
compared: four cycles of the cycle semantics and every rule fired once in
the kernel, in both modes, the problems and lints, the flattening, and the
SystemVerilog of the design and of its flattening. `Design` has functions
inside and no decidable equality, so this is how two designs are compared:
by what they do. -/
def behavior (O : Oracle) (D : Design) : List String :=
  [Mode.fjfj, .strict].flatMap (fun m =>
    [render (runDesign m O D 4), render (fireDesign m O D D.ruleNames)]) ++
  [(check (.of D)).out, D.flatten.toString, toString D.toVerilog, toString D.flatten.toVerilog]

/-- Whether `D` survives printing, parsing and elaborating: the result
prints as `D` does and behaves as `D` does. -/
def roundTrips (O : Oracle) (D : Design) : Bool :=
  match reparse D with
  | .ok D' => D'.toString == D.toString && behavior O D' == behavior O D
  | .error _ => false

-- Every example, and every example flattened, under its oracle.
#guard all.all fun e => roundTrips e.oracle e.design
#guard all.all fun e => roundTrips e.oracle e.design.flatten

/-! ## Corner cases of the printer -/

namespace corner

/-- A register with a reset. -/
def r : Reg := .mk' (.bits 8) 5 (reset := some "rst")

/-- A register of unit, whose value is `tt`. -/
def t : Reg := .mk' .unit 0

/-- A memory on the clock `slow`, every entry of which holds 7. -/
def same : Mem := .mk' 3 4 7 (clock := "slow")

/-- A memory whose entry 1 holds 9 and the others 0. -/
def sparse : Mem where
  addr := 2
  data := 8
  clock := "clk"
  init a := if a = 1 then 9 else 0

/-- What the extern `f` offers. -/
def ext : Interface := ⟨[⟨"apply", .bits 8, .bits 8, "clk"⟩], [⟨"push", .bits 4, "clk"⟩]⟩

/-- `r`, `t`, `same`, `sparse`, and the extern `f`, which its oracle knows
as `ext`. -/
def scope : Scope :=
  [("r", r.iface), ("t", t.iface), ("same", same.iface), ("sparse", sparse.iface), ("f", ext)]

/-- An input and an output. -/
def iface : Interface := ⟨[⟨"peek", .bits 2, .bits 8, "clk"⟩], [⟨"poke", .bits 8, "clk"⟩]⟩

/-- `abort`s whose type no position gives, which print with their types. -/
def untyped : Rule scope where
  name := "untyped"
  clock := "clk"
  body :=
    .let_ "x" (.abort : Action scope [] (.bits 8))
      (.seq (.wr .p0 0 (.binop .add .abort .abort))
      (.seq (.wr .p1 0 (.unop .not (.abort : Action scope _ (.bits 8))))
      (.seq (.memWr .p0 3 .abort .abort)
      (.seq (.wr .p0 0 (.binop .lshr (.rd .p0 0) (.abort : Action scope _ (.bits 3))))
        (.wr .p0 0 (.unop (.zext 8)
          (.binop .sel (.rd .p0 0) (.abort : Action scope _ (.bits 2)))))))))

/-- `r.rd0 == 0`. -/
def c₁ {Γ : Ctx} : Action scope Γ .bool := .binop .eq (.rd .p0 0) (.const 0)

/-- `r.rd1 <u 9`. -/
def c₂ {Γ : Ctx} : Action scope Γ .bool := .binop .ult (.rd .p1 0) (.const 9)

/-- The layouts of `if`: a nested `if` without `else` in a branch that has
one, an `if` without `else` before `;`, a branch that is a sequence, an
`else if` chain whose branch is a block, and a statement in an operand. -/
def layout : Rule scope where
  name := "layout"
  clock := "clk"
  body :=
    .seq (.ite c₁ (.when c₂ (.wr .p0 0 (.const 1))) (.wr .p0 0 (.const 2)))
    (.seq (.when c₁ (.wr .p0 0 (.const 3)))
    (.seq (.when c₁ (.seq (.wr .p0 0 (.const 4)) (.wr .p0 1 .skip)))
    (.seq (.ite c₁ (.wr .p0 0 (.const 5))
        (.ite c₂ (.seq (.wr .p0 0 (.const 6)) (.wr .p0 1 .skip)) (.wr .p0 0 (.const 7))))
      (.wr .p0 0 (.binop .add (.seq (.wr .p0 1 .skip) (.rd .p0 0)) (.const 1))))))

/-- A rule on the other clock. -/
def slowTick : Rule scope where
  name := "slowTick"
  clock := "slow"
  body := .memWr .p0 2 (.const 0) (.const 1)

/-- The methods, the rules, and a schedule per clock. -/
def body : Body scope where
  iface := iface
  rules := [untyped, layout, slowTick]
  values := (ValueBodies.cons (.memRd .p1 3 (.var .here)) .nil : ValueBodies scope iface.values).get
  actions :=
    (ActionBodies.cons
      (.seq (.act 4 0 (.unop (.slice 0 4) (.var .here))) (.wr .p1 0 (.call 4 0 (.var .here)))) .nil :
      ActionBodies scope iface.actions).get
  schedule :=
    Body.perClock [("clk", [.actionAt 0, .valueAt 0, .ruleAt 0, .ruleAt 1]), ("slow", [.ruleAt 2])]

/-- The design. -/
def design : Design where
  name := "corner"
  clocks := ["clk", "slow"]
  resets := [⟨"rst", "clk", .sync⟩]
  iface := iface
  top := .node' body
    (.cons "r" (.reg r) (.cons "t" (.reg t) (.cons "same" (.mem same)
      (.cons "sparse" (.mem sparse) (.cons "f" (.extern "ext" ext) .nil)))))

end corner

-- How the corner cases print. An `abort` whose type nothing else gives is
-- written with it: the value of a `let`, the operand of a unary operator,
-- one of two operands that have one type, a shift amount, an index. A
-- statement inside an expression is on lines of its own, so a block always
-- starts a line. A memory's contents are one value or its entries, without
-- the zeros at the end.
#guard corner.design.toString == r#"design corner
clock clk
clock slow
reset rst : sync @clk
module top : { value peek : bits 2 -> bits 8 @clk; action poke : bits 8 @clk }
  reg r : bits 8 @clk = 0x05#8 reset rst
  reg t : unit @clk = tt
  mem same : [bits 3] bits 4 @slow = 0x7#4
  mem sparse : [bits 2] bits 8 @clk = [0x00#8, 0x09#8]
  extern f = ext : {
      value apply : bits 8 -> bits 8 @clk;
      action push : bits 4 @clk }
  rule untyped @clk =
    let x = (abort : bits 8) in
    r.wr0((abort : bits 8) + abort);
    r.wr1(not((abort : bits 8)));
    sparse.wr0((abort : bits 2), abort);
    r.wr0(r.rd0 >> (abort : bits 3));
    r.wr0(zext[8](r.rd0[(abort : bits 2)]))
  rule layout @clk =
    if r.rd0 == 0x00#8 then
      if r.rd1 <u 0x09#8 then r.wr0(0x01#8)
    else r.wr0(0x02#8);
    if r.rd0 == 0x00#8 then r.wr0(0x03#8);
    if r.rd0 == 0x00#8 then
      r.wr0(0x04#8);
      t.wr0();
    if r.rd0 == 0x00#8 then r.wr0(0x05#8)
    else if r.rd1 <u 0x09#8 then
      r.wr0(0x06#8);
      t.wr0()
    else r.wr0(0x07#8);
    r.wr0((t.wr0();
         r.rd0) +
        0x01#8)
  rule slowTick @slow =
    same.wr0(0x0#3, 0x1#4)
  method peek(arg) =
    sparse.rd1(arg)
  method poke(arg) =
    f.push(slice[0,4](arg));
    r.wr1(f.apply(arg))
  schedule clk = [action poke; value peek; untyped; layout]
  schedule slow = [slowTick]"#

#guard roundTrips .empty corner.design
#guard roundTrips .empty corner.design.flatten

-- A memory every entry of which holds one value prints as that value,
-- whatever its size.
#guard toString ((Module.mem (.mk' 17 8 3)).pretty "big") ==
  "mem big : [bits 17] bits 8 @clk = 0x03#8"

/-! ## Large memories

Their contents print in the sparse form when it is shorter, the most
common value and the entries that differ, and read back exactly: a memory
of `2 ^ 12` bytes and one of `2 ^ 17` nibbles, each written by a rule that
walks it, print, parse and print the same, and run the same, in the plain
trace too, whose digest covers every entry. -/

namespace big

/-- `2 ^ 12` bytes: `0x5a`, but at the addresses that are 1 modulo 97,
which hold their address's low byte. -/
def m12 : Mem where
  addr := 12
  data := 8
  clock := "clk"
  init a := if a.toNat % 97 = 1 then a.setWidth 8 else 0x5a

/-- `2 ^ 17` nibbles: 0, but for five, two of them past `2 ^ 16`. -/
def m17 : Mem where
  addr := 17
  data := 4
  clock := "clk"
  init a := match a.toNat with
    | 3 => 1 | 100 => 0xf | 65536 => 7 | 70000 => 2 | 131071 => 3 | _ => 0

/-- An address register `i`, a sum `r`, and `m12`. -/
def scope12 : Scope := [("i", (Reg.mk' (.bits 12) 1).iface), ("r", (Reg.mk' (.bits 8) 0).iface),
  ("m", m12.iface)]

/-- `walk` adds the entry at `i` to `r` and writes `r` at `i + 0x800`, then
moves `i` on by 97. -/
def d12 : Design where
  name := "big12"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top := .node' (S := scope12)
    (.noMethods
      [{ name := "walk", clock := "clk",
         body := .seq (.wr .p0 1 (.binop .add (.rd .p0 1) (.memRd .p0 2 (.rd .p0 0))))
           (.seq (.memWr .p0 2 (.binop .add (.rd .p0 0) (.const 0x800)) (.rd .p0 1))
             (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 97)))) }]
      (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "i" (.reg (.mk' (.bits 12) 1)) (.cons "r" (.reg (.mk' (.bits 8) 0))
      (.cons "m" (.mem m12) .nil)))

/-- The same over `m17`, from address 3 by `0x10001`. -/
def scope17 : Scope := [("i", (Reg.mk' (.bits 17) 3).iface), ("r", (Reg.mk' (.bits 4) 0).iface),
  ("m", m17.iface)]

/-- `walk` over `m17`. -/
def d17 : Design where
  name := "big17"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top := .node' (S := scope17)
    (.noMethods
      [{ name := "walk", clock := "clk",
         body := .seq (.wr .p0 1 (.binop .add (.rd .p0 1) (.memRd .p0 2 (.rd .p0 0))))
           (.seq (.memWr .p0 2 (.binop .add (.rd .p0 0) (.const 0x10000)) (.rd .p0 1))
             (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 0x10001)))) }]
      (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "i" (.reg (.mk' (.bits 17) 3)) (.cons "r" (.reg (.mk' (.bits 4) 0))
      (.cons "m" (.mem m17) .nil)))

/-- Whether the design reads back as itself and its plain trace, digests
included, is the same for 6 cycles. -/
def exact (D : Design) : Bool :=
  roundTrips .empty D &&
    match reparse D with
    | .ok D' => Cpp.runPlain .fjfj .empty D' 6 == Cpp.runPlain .fjfj .empty D 6
    | .error _ => false

end big

#guard big.exact big.d12
#guard big.exact big.d17
-- Sparse, and spread over lines as any long contents are.
#guard (big.d17.toString.splitOn "\n").contains
  "  mem m : [bits 17] bits 4 @clk = [default 0x0#4; 3: 0x1#4, 100: 0xf#4,"
#guard (big.d17.toString.splitOn "\n").contains "   65536: 0x7#4, 70000: 0x2#4, 131071: 0x3#4]"
#guard (big.d12.toString.splitOn "\n").contains
  "  mem m : [bits 12] bits 8 @clk = [default 0x5a#8; 1: 0x01#8, 98: 0x62#8,"
-- The walk reads entries that the contents list, and writes others.
#guard ((Cpp.runPlain .fjfj .empty big.d17 6).splitOn "\n").contains "  r = 0x1#4"

/-! ## Text written by hand

Parsed, elaborated and printed again, which shows what the parser made of
it: the printer lays every block out on lines of its own. -/

/-- The text parsed, elaborated and printed, or its error. -/
def reprint (src : String) : String :=
  match Design.parse src with
  | .ok D => D.toString
  | .error e => e.toString

/-- A design whose top module has a register `r` of 8 bits, then `rest`. -/
def withReg (rest : String) : String :=
  "design d\nclock clk\nmodule top : {}\n  reg r : bits 8 @clk = 0\n" ++ rest

/-- `withReg` with the rule `a`, whose body is `body`, scheduled. -/
def rule (body : String) : String :=
  withReg ("  rule a @clk =\n" ++ body ++ "  schedule clk = [a]\n")

/-- What `rule` prints as, given the printed rule's body. -/
def printed (body : String) : String :=
  "design d\nclock clk\nmodule top : {}\n  reg r : bits 8 @clk = 0x00#8\n  rule a @clk =\n" ++
    body ++ "\n  schedule clk = [a]"

-- Literals without a width take the width of their position; `0b` ones
-- have as many bits as digits.
#guard reprint (rule "    r.wr0((r.rd0 * 3) + 1)\n") ==
  printed "    r.wr0((r.rd0 * 0x03#8) + 0x01#8)"
#guard reprint (rule "    if slice[0,2](r.rd0) == 0b10 then r.wr0(0x2a)\n") ==
  printed "    if slice[0,2](r.rd0) == 0x2#2 then r.wr0(0x2a#8)"

-- A `;` after an `if` on one line: what follows runs after the `if`, at
-- the column of the `if`, and in its branch when indented under it.
#guard reprint (rule "    if r.rd0 == 0 then r.wr0(1);\n    r.wr0(2)\n") ==
  printed "    if r.rd0 == 0x00#8 then r.wr0(0x01#8);\n    r.wr0(0x02#8)"
#guard reprint (rule "    if r.rd0 == 0 then\n      r.wr0(1);\n      r.wr0(2)\n") ==
  printed "    if r.rd0 == 0x00#8 then\n      r.wr0(0x01#8);\n      r.wr0(0x02#8)"
-- On one line, a `;` after a branch also ends the `if`.
#guard reprint (rule "    if r.rd0 == 0 then r.wr0(1); r.wr0(2)\n") ==
  printed "    if r.rd0 == 0x00#8 then r.wr0(0x01#8);\n    r.wr0(0x02#8)"

-- An `else` at the start of a line belongs to the `if` whose line starts
-- at its column; one on the line of its branch, to the innermost `if`.
#guard reprint (rule
    "    if r.rd0 == 0 then\n      if r.rd1 == 1 then r.wr0(1)\n    else r.wr0(2)\n") ==
  printed "    if r.rd0 == 0x00#8 then\n      if r.rd1 == 0x01#8 then r.wr0(0x01#8)\n    else r.wr0(0x02#8)"
#guard reprint (rule
    "    if r.rd0 == 0 then\n      if r.rd1 == 1 then r.wr0(1)\n      else r.wr0(2)\n") ==
  printed "    if r.rd0 == 0x00#8 then\n      if r.rd1 == 0x01#8 then r.wr0(0x01#8) else r.wr0(0x02#8)"

-- A `let`'s body is the rest of its block; between parentheses, a block
-- goes on to the closing one.
#guard reprint (rule "    let v = r.rd0 in r.wr0(v);\n    r.wr1(v)\n") ==
  printed "    let v = r.rd0 in\n    r.wr0(v);\n    r.wr1(v)"
#guard reprint (rule "    r.wr0((let v = r.rd0 in v) + 1)\n") ==
  printed "    r.wr0((let v = r.rd0 in\n         v) +\n        0x01#8)"

-- Comments, a method's argument under another name, an instance declared
-- after the rule that calls it, `bool`, and dotted names.
#guard reprint ("design d\nclock clk // the only clock\n" ++
    "module top : { action put : bool @clk }\n" ++
    "  method put(b) =\n    q.x.wr0(b) // the argument\n" ++
    "  reg q.x : bool @clk = 0b1\n") ==
  "design d\nclock clk\nmodule top : { action put : bits 1 @clk }\n" ++
    "  reg q.x : bits 1 @clk = 0x1#1\n  method put(arg) =\n    q.x.wr0(arg)"

-- A memory without contents is all zeros, and one with fewer entries than
-- it has holds 0 in the others.
#guard reprint "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk\n" ==
  "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = 0x0#4"
#guard reprint "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = [1, 0x2#4]\n" ==
  "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = [0x1#4, 0x2#4]"
-- The sparse form: a value for every entry but those given by address,
-- which prints as the list form when that is shorter, and in the sparse
-- form, with the most common value, otherwise.
#guard reprint "design d\nmodule top : {}\n  mem m : [bits 4] bits 4 @clk = [default 7; 3: 1, 0xa: 2]\n" ==
  "design d\nmodule top : {}\n  mem m : [bits 4] bits 4 @clk = [default 0x7#4; 3: 0x1#4, 10: 0x2#4]"
#guard reprint "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = [default 0; 1: 5]\n" ==
  "design d\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = [0x0#4, 0x5#4]"
#guard reprint "design d\nmodule top : {}\n  mem m : [bits 4] bits 4 @clk = [default 1; 0: 0, 1: 0]\n" ==
  "design d\nmodule top : {}\n  mem m : [bits 4] bits 4 @clk = [default 0x1#4; 0: 0x0#4, 1: 0x0#4]"
#guard reprint ("design d\nmodule top : {}\n  mem m : [bits 3] bits 4 @clk = " ++
    "[default 0; 0: 1, 1: 1, 2: 1, 3: 1, 4: 1, 5: 1]\n") ==
  "design d\nmodule top : {}\n  mem m : [bits 3] bits 4 @clk = [default 0x1#4; 6: 0x0#4, 7: 0x0#4]"
-- A memory's write with two constants takes its widths from the memory.
#guard reprint ("design d\nclock clk\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk\n" ++
    "  rule w @clk =\n    m.wr1(3, 9)\n") ==
  "design d\nclock clk\nmodule top : {}\n  mem m : [bits 2] bits 4 @clk = 0x0#4\n" ++
    "  rule w @clk =\n    m.wr1(0x3#2, 0x9#4)"

/-- The design of `examples/collatz.tuna`, written by hand as it is there
(the `cli-files` test reads the files themselves). -/
def collatzText : String := r#"// The Collatz sequence (Kôika §2.1).
design collatz
clock clk
module top : {}
  reg r : bits 8 @clk = 7
  rule divide @clk =
    let v = r.rd0 in
    if slice[0,1](v) == 0 then r.wr0(v >> 1#8)
  rule multiply @clk =
    let v = r.rd0 in
    if slice[0,1](v) == 1 then r.wr0((3 * v) + 1)
  schedule clk = [divide; multiply]
"#

-- It reads as the example it is written after.
#guard reprint collatzText == collatz.design.toString

/-! ## Errors

Each with where it is, line and column, and what is wrong. -/

/-- The error of a text, `line:col: message`, or `ok`. -/
def errorOf (src : String) : String :=
  match Design.parse src with
  | .ok _ => "ok"
  | .error e => e.toString

-- The lexer.
#guard errorOf "design d\n\tclock clk\n" ==
  "2:1: a tab character; indentation is significant, so indent with spaces"
#guard errorOf (rule "    r.wr0(0x1ff#8)\n") == "6:11: 0x1ff does not fit in 8 bits"
#guard errorOf (rule "    r.wr0(0x1fg)\n") == "6:11: unexpected `g` after the number 0x1f"
#guard errorOf (rule "    r.wr0(1 % 2)\n") == "6:13: unexpected character `%`"

-- The parser: what was expected, and what came.
#guard errorOf "module top : {}" == "1:1: expected `design` and the design's name, found `module`"
#guard errorOf "design" == "1:7: expected the name of the design, found the end of the file"
#guard errorOf "design d\nclock clk\nmodule top : {}\n  reg r : bits 8 = 0\n" ==
  "4:18: expected `@` and a clock, found `=`"
#guard errorOf (withReg "  wire w : bits 8 @clk\n") ==
  "5:3: expected a declaration: `reg`, `mem`, `extern`, `inst`, `rule`, `method` or `schedule`, found `wire`"
#guard errorOf (rule "    r.wr0(r.rd0 + 1 + 2)\n") ==
  "6:21: an operand of `+` that is an infix operation is written in parentheses"
#guard errorOf (rule "    r.wr0(1) r.wr0(2)\n") == "6:14: expected `;` or the end of the line, found `r`"
#guard errorOf (rule "    r.wr0(1);\n     r.wr0(2)\n") ==
  "7:6: a statement after `;` starts a line at the column of the statements before it"
#guard errorOf (withReg "  rule a @clk =\n    r.wr0(1);\n") ==
  "7:1: expected a statement after `;`, found the end of the file"
#guard errorOf (rule "    let if = 1 in\n    skip\n") ==
  "6:9: expected the name of the variable `let` binds, found the keyword `if`"
#guard errorOf (rule "    r.wr0(r.rd0 + if r.rd0 == 0 then 1 else 2)\n") ==
  "6:19: `if` inside an expression is written in parentheses"
#guard errorOf (withReg "  reg s : bits 8 @clk = 0\n   reg u : bits 8 @clk = 0\n") ==
  "6:4: a declaration of this module starts at column 3, the column of its first"
#guard errorOf (withReg "  inst q =\n    module p : {}\n") ==
  "6:5: the module of instance q is named p; the two names are the same"

-- The elaborator: names.
#guard errorOf (rule "    q.deq()\n") == "6:5: unknown instance q; the instances in scope are r"
#guard errorOf (rule "    r.wr2(1)\n") ==
  "6:5: r has no method wr2; its methods are rd0, rd1, wr0 and wr1"
#guard errorOf (rule "    r.wr0(y)\n") == "6:11: unknown variable y"
#guard errorOf (withReg "  reg r : bits 2 @clk = 0\n") == "5:3: instance r is declared twice"
#guard errorOf (withReg "  rule a @clk =\n    skip\n  rule a @clk =\n    skip\n") ==
  "7:3: rule a is declared twice"
-- A clock or a reset declared twice elaborates, as the IR holds it, and is
-- a problem of the design (`tuna check`), with the message it has for a
-- design written in Lean.
#guard (Design.parse "design d\nclock clk\nclock clk\nmodule top : {}\n").toOption.map
    (·.problems) == some [.clockDeclaredTwice "clk"]
#guard (Design.parse
    "design d\nclock clk\nreset r : sync @clk\nreset r : async @clk\nmodule top : {}\n").toOption.map
    (·.problems) == some [.resetDeclaredTwice "r"]
#guard errorOf (withReg "  rule a @clk =\n    skip\n  schedule clk = [b]\n") ==
  "7:19: no rule named b in this module; its rules are a"
#guard errorOf (withReg "  rule a @clk =\n    skip\n  schedule fast = [a]\n") ==
  "7:3: a schedule for clock fast, which the design does not declare"

-- Types, with both of them.
#guard errorOf (rule "    r.wr0(0x1#4)\n") ==
  "6:11: type mismatch in the argument of r.wr0: expected bits 8, found bits 4"
#guard errorOf (rule "    r.wr0(r.rd0 + 0x1#4)\n") ==
  "6:19: type mismatch in the operands of `+`: expected bits 8, found bits 4"
#guard errorOf (rule "    if r.rd0 then skip\n") ==
  "6:8: type mismatch in the condition: expected bits 1, found bits 8"
#guard errorOf (rule "    r.rd0\n") ==
  "6:5: type mismatch in the body of rule a: expected unit, found bits 8"
#guard errorOf "design d\nclock clk\nmodule top : {}\n  reg r : bits 8 @clk = 0x0#4\n" ==
  "4:25: type mismatch in the initial value of r: expected bits 8, found bits 4"
#guard errorOf (rule "    let x = abort in\n    skip\n") ==
  "6:13: the type of `abort` is not known here; give it one, `(abort : bits n)`"
#guard errorOf (rule "    let x = 3 in\n    skip\n") ==
  "6:13: the width of 3 is not known here; give it one, 3#w"
#guard errorOf (rule "    r.wr0(r.rd0 >> 1)\n") ==
  "6:20: the width of 1 is not known here; give it one, 1#w"

-- Arity, methods and bodies.
#guard errorOf (rule "    r.wr0()\n") == "6:5: r.wr0 takes an argument, of type bits 8"
#guard errorOf (rule "    r.wr0(0x1#16, 1)\n") ==
  "6:11: the arguments of r.wr0 have 8 bits together, and the first alone has 16"
#guard errorOf (rule "    r.wr0(0x1#4, 0x1#8)\n") ==
  "6:18: type mismatch in the arguments of r.wr0: expected bits 4, found bits 8"
#guard errorOf "design d\nmodule top : { value get : unit -> bits 8 @clk }\n" ==
  "2:16: value method get has no body; write it as `method get(arg) = ...`"
#guard errorOf (withReg "  method put(arg) =\n    skip\n") ==
  "5:3: method put is not in the module's interface"
#guard errorOf "design d\nmodule top : { action a : unit @c; value a : unit -> unit @c }\n" ==
  "2:36: method a is declared twice"
#guard errorOf "design d\nmodule top : {}\n  mem m : [bits 1] bits 8 @clk = [1, 2, 3]\n" ==
  "3:34: m has 2 entries, and 3 initial values are given"
#guard errorOf "design d\nmodule top : {}\n  mem m : [bits 1] bits 8 @clk = [default 0; 2: 1]\n" ==
  "3:46: m has 2 entries, and 2 is not the address of one"
#guard errorOf "design d\nmodule top : {}\n  mem m : [bits 2] bits 8 @clk = [default 0; 1: 1, 1: 2]\n" ==
  "3:52: the entry at 1 of m is given twice"
#guard errorOf "design d\nmodule top : {}\n  mem m : [bits 2] bits 8 @clk = [default 0, 1: 1]\n" ==
  "3:44: expected `;` after the value of the entries not listed, found `,`"
#guard errorOf "design d\nmodule top : {}\n  mem m : [bits 2] bits 8 @clk = [default 0; 1#2: 1]\n" ==
  "3:46: expected an entry's address, a number without a width, found `1#2`"
-- A memory larger than the backends support, with their message
-- (`Mem.unsupported?`).
#guard errorOf "design d\nmodule top : {}\n  mem big : [bits 21] bits 8 @clk\n" ==
  "3:3: memory big has 2 ^ 21 entries (up to 2 ^ 20 are supported)"

/-! ## The driver on design files -/

/-- The files `Main` would have read: `c.tuna` holds `collatz`, `f.txt`
`fifoPipe`, `p.tuna` `pipeline`, and `bad.tuna` an error. -/
def files : Files :=
  [("c.tuna", .ok collatz.design.toString), ("f.txt", .ok fifoPipe.design.toString),
   ("p.tuna", .ok pipeline.design.toString), ("bad.tuna", .ok (rule "    q.deq()\n")),
   ("gone.tuna", .error "no such file or directory")]

-- Every command takes a file where it takes an example; a file's design
-- does what the example does.
#guard [["print"], ["flatten"], ["check"], ["run"], ["run", "3"], ["verilog"],
    ["fire", "divide", "multiply"]].all fun cmd =>
  exec (cmd.take 1 ++ ["c.tuna"] ++ cmd.drop 1) files == exec (cmd.take 1 ++ ["collatz"] ++ cmd.drop 1)
#guard exec ["print", "--flatten", "f.txt"] files == exec ["flatten", "fifoPipe"]
#guard exec ["parse", "c.tuna"] files == { out := "c.tuna: design collatz, 2 instances, 2 rules\n" }
#guard exec ["parse", "collatz"] files == { out := "collatz: design collatz, 2 instances, 2 rules\n" }
-- A file's externs are the library's, which has none of the pipeline's, so
-- their calls abort, as under no oracle at all.
#guard exec ["run", "p.tuna", "2"] files == { out := render (runDesign .fjfj .empty pipeline.design 2) }
-- Errors go to standard error, with exit code 2.
#guard exec ["check", "bad.tuna"] files ==
  { err := "tuna: bad.tuna:6:5: unknown instance q; the instances in scope are r\n", code := 2 }
#guard exec ["print", "gone.tuna"] files ==
  { err := "tuna: cannot read gone.tuna: no such file or directory\n", code := 2 }
#guard exec ["print", "unread.tuna"] files == { err := "tuna: cannot read unread.tuna\n", code := 2 }
#guard exec ["fire", "c.tuna", "nope"] files ==
  { err := "tuna: collatz has no rule named nope; its rules are divide, multiply\n", code := 2 }
#guard (exec ["parse"] files).err.startsWith "tuna: wrong arguments for parse\nusage:"
