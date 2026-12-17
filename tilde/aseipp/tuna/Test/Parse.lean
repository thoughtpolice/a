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
    .seq (.ite c₁ (.ifThen c₂ (.wr .p0 0 (.const 1))) (.wr .p0 0 (.const 2)))
    (.seq (.ifThen c₁ (.wr .p0 0 (.const 3)))
    (.seq (.ifThen c₁ (.seq (.wr .p0 0 (.const 4)) (.wr .p0 1 .skip)))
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
      (.cons "sparse" (.mem sparse) (.cons "f" (.extern "ext" ext []) .nil)))))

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

-- Literals without a width take the width of their position: the other
-- operand's, an argument's, a condition's (bool's, 0 or 1), the other
-- branch's, a pattern's (the value's), a register's; in decimal,
-- hexadecimal or binary alike. A binary one where nothing gives a width has
-- as many bits as digits.
#guard reprint (rule "    r.wr0(r.rd0 * 3 + 1)\n") ==
  printed "    r.wr0(r.rd0 * 0x03#8 + 0x01#8)"
#guard reprint (rule "    if slice[0,2](r.rd0) == 0b10 then r.wr0(0x2a)\n") ==
  printed "    if slice[0,2](r.rd0) == 0x2#2 then r.wr0(0x2a#8)"
#guard reprint (rule "    if r.rd0 == 0b1 && 1 then r.wr0(0b11)\n") ==
  printed "    if r.rd0 == 0x01#8 & 0x1#1 then r.wr0(0x03#8)"
#guard reprint (rule "    let x = (if r.rd0 <u 0xf then 1 else r.rd1) in\n    r.wr0(x)\n") ==
  printed "    let x = (if r.rd0 <u 0x0f#8 then 0x01#8 else r.rd1) in\n    r.wr0(x)"
#guard reprint (rule "    let x = 0b101 in\n    r.wr0(zext[8](x ++ 0b1 ++ x))\n") ==
  printed "    let x = 0x5#3 in\n    r.wr0(zext[8](x ++ 0x1#1 ++ x))"
#guard reprint (rule "    if 0b101 == 0b111 then r.wr0(0)\n") ==
  printed "    if 0x5#3 == 0x7#3 then r.wr0(0x00#8)"

-- Precedence, from `*` to `||`, every operator left-associative
-- (`Surface.precedence`); the printer writes the parentheses it needs and
-- no others.
#guard reprint (rule "    r.wr0(r.rd0 + 1 * 2)\n") ==
  printed "    r.wr0(r.rd0 + 0x01#8 * 0x02#8)"
#guard reprint (rule "    r.wr0((r.rd0 + 1) * 2)\n") ==
  printed "    r.wr0((r.rd0 + 0x01#8) * 0x02#8)"
#guard reprint (rule "    r.wr0(r.rd0 - 1 - 2)\n") ==
  printed "    r.wr0(r.rd0 - 0x01#8 - 0x02#8)"
#guard reprint (rule "    r.wr0(r.rd0 - (1 - 2))\n") ==
  printed "    r.wr0(r.rd0 - (0x01#8 - 0x02#8))"
#guard reprint (rule "    r.wr0(r.rd0 << 1#3 | r.rd1 >> 2#3 ^ r.rd0 & 3)\n") ==
  printed "    r.wr0(r.rd0 << 0x1#3 | r.rd1 >> 0x2#3 ^ r.rd0 & 0x03#8)"
#guard reprint (rule "    r.wr0((r.rd0 | r.rd1) & 3)\n") ==
  printed "    r.wr0((r.rd0 | r.rd1) & 0x03#8)"
-- `a ++ b ++ c` is `(a ++ b) ++ c`, which a call prints as two arguments;
-- `++` binds looser than `+`.
#guard reprint (rule "    r.wr0(slice[0,2](r.rd0) ++ slice[0,3](r.rd1) ++ slice[0,3](r.rd0))\n") ==
  printed "    r.wr0(slice[0,2](r.rd0) ++ slice[0,3](r.rd1), slice[0,3](r.rd0))"
#guard reprint (rule "    r.wr0(0x1#4 ++ slice[0,4](r.rd0) + 1)\n") ==
  printed "    r.wr0(0x1#4, slice[0,4](r.rd0) + 0x1#4)"
-- Comparisons bind tighter than `&`, `^` and `|`.
#guard reprint (rule "    if r.rd0 == 0 & r.rd1 <u 3 | r.rd0 <=s r.rd1 then r.wr0(1)\n") ==
  printed "    if r.rd0 == 0x00#8 & r.rd1 <u 0x03#8 | r.rd0 <=s r.rd1 then r.wr0(0x01#8)"
-- `!=` is `not(a == b)`, and `>u`, `>=u`, `>s` and `>=s` are `<u`, `<=u`,
-- `<s` and `<=s` with the operands swapped.
#guard reprint (rule "    if r.rd0 != 0 then r.wr0(1)\n") ==
  printed "    if not(r.rd0 == 0x00#8) then r.wr0(0x01#8)"
#guard reprint (rule ("    if r.rd0 >u 1 then r.wr0(1);\n    if r.rd0 >=u 2 then r.wr0(2);\n" ++
    "    if r.rd0 >s 3 then r.wr0(3);\n    if r.rd0 >=s r.rd1 then r.wr0(4)\n")) ==
  printed ("    if 0x01#8 <u r.rd0 then r.wr0(0x01#8);\n    if 0x02#8 <=u r.rd0 then r.wr0(0x02#8);\n" ++
    "    if 0x03#8 <s r.rd0 then r.wr0(0x03#8);\n    if r.rd1 <=s r.rd0 then r.wr0(0x04#8)")
-- `&&` and `||` are `&` and `|` on bool operands, looser than `|`, `&&`
-- tighter than `||`.
#guard reprint (rule "    if r.rd0 == 0 || r.rd1 == 1 && r.rd0 <u 2 then r.wr0(1)\n") ==
  printed "    if r.rd0 == 0x00#8 | r.rd1 == 0x01#8 & r.rd0 <u 0x02#8 then r.wr0(0x01#8)"
#guard reprint (rule "    if (r.rd0 == 0 || r.rd1 == 1) && 1 then r.wr0(1)\n") ==
  printed "    if (r.rd0 == 0x00#8 | r.rd1 == 0x01#8) & 0x1#1 then r.wr0(0x01#8)"
#guard reprint (rule "    if slice[0,1](r.rd0) | slice[1,1](r.rd0) && 1 then r.wr0(1)\n") ==
  printed "    if (slice[0,1](r.rd0) | slice[1,1](r.rd0)) & 0x1#1 then r.wr0(0x01#8)"

-- A guard, `when c`, is `if c then body else abort`, as the printer
-- writes it; a method may have one too.
#guard reprint (withReg "  rule a @clk when r.rd0 == 0 =\n    r.wr0(1)\n  schedule clk = [a]\n") ==
  printed "    if r.rd0 == 0x00#8 then r.wr0(0x01#8) else abort"
#guard reprint (withReg
    "  rule a @clk when r.rd0 != 0 && r.rd1 <u 4 =\n    r.wr0(1);\n    r.wr1(2)\n  schedule clk = [a]\n") ==
  printed "    if not(r.rd0 == 0x00#8) & r.rd1 <u 0x04#8 then\n      r.wr0(0x01#8);\n      r.wr1(0x02#8)\n    else abort"
#guard reprint ("design d\nclock clk\nmodule top : { value get : bits 8 -> bits 8 @clk }\n" ++
    "  reg r : bits 8 @clk = 0\n  method get(x) when x <u 3 =\n    r.rd0 + x\n") ==
  "design d\nclock clk\nmodule top : { value get : bits 8 -> bits 8 @clk }\n" ++
    "  reg r : bits 8 @clk = 0x00#8\n  method get(arg) =\n    if arg <u 0x03#8 then r.rd0 + arg else abort"

-- `match` is the chain of `if`s on the value: patterns are literals of its
-- width or `_`, the arms blocks on lines of their own or expressions on the
-- line of `=>`, a `|` before a pattern and `=>` the next arm rather than an
-- operator. A variable is matched as it is.
#guard reprint (rule ("    let v = r.rd0 in\n    match v with\n    | 0 => r.wr0(1)\n" ++
    "    | 0x3#8 =>\n      r.wr0(2);\n      r.wr1(3)\n    | _ => r.wr0(4)\n    end\n")) ==
  printed ("    let v = r.rd0 in\n    if v == 0x00#8 then r.wr0(0x01#8)\n" ++
    "    else if v == 0x03#8 then\n      r.wr0(0x02#8);\n      r.wr1(0x03#8)\n    else r.wr0(0x04#8)")
-- Any other value is bound once, `let m = e in`, and without `_` the chain
-- has no last `else`, which arms of type unit allow.
#guard reprint (rule "    match r.rd0 with | 1 => r.wr0(2) | 2 => r.wr0(3) end\n") ==
  printed ("    let m = r.rd0 in\n    if m == 0x01#8 then r.wr0(0x02#8)\n" ++
    "    else if m == 0x02#8 then r.wr0(0x03#8)")
-- The bound name is one the arms do not use.
#guard reprint (rule "    let m = r.rd1 in\n    match r.rd0 with | 1 => r.wr0(m) | _ => skip end\n") ==
  reprint (rule "    let m = r.rd1 in\n    let m_1 = r.rd0 in\n    if m_1 == 1 then r.wr0(m)\n")
-- A `match` is an expression too, ended by `end`; `|` between operands is
-- still `|`, and a `match` nests, the outer one's name avoiding the inner
-- one's.
#guard reprint (rule ("    r.wr0(match slice[0,2](r.rd0) with | 0 => 1 | 1 => r.rd1 | r.rd0 " ++
    "| _ => match r.rd1 with | 0 => 2 | _ => 3 end end + 1);\n    r.wr1(0)\n")) ==
  reprint (rule ("    r.wr0((let m_1 = slice[0,2](r.rd0) in if m_1 == 0 then 1 else if m_1 == 1 then " ++
    "r.rd1 | r.rd0 else (let m = r.rd1 in if m == 0 then 2 else 3)) + 1);\n    r.wr1(0)\n"))
#guard reprint (rule ("    match r.rd0 with\n    | 0 =>\n      match r.rd1 with\n" ++
    "      | 1 => r.wr0(1)\n      end;\n      r.wr1(2)\n    | _ => skip\n    end;\n    r.wr0(3)\n")) ==
  reprint (rule ("    (let m_1 = r.rd0 in\n    if m_1 == 0 then\n      (let m = r.rd1 in\n" ++
    "      if m == 1 then r.wr0(1));\n      r.wr1(2));\n    r.wr0(3)\n"))

-- Named constants: a literal with a width is a value, a number without
-- one also a width, a slice's or an operator's parameter and a literal that
-- takes its width from where it is used; a module's hide the design's, and
-- variables hide both. They are substituted, so the design prints without
-- them.
#guard reprint ("design d\nclock clk\nconst W = 8\nconst K = 0x3#4\nconst ONE = 1\n" ++
    "module top : { value get : bits W -> bits W @clk }\n  const K = 0x05#8\n" ++
    "  reg r : bits W @clk = ONE\n  reg s : bits 4 @clk = 0\n  mem m : [bits 2] bits W @clk = [ONE, K]\n" ++
    "  rule a @clk =\n    let v = zext[W](slice[ONE,4](r.rd0)) in\n    r.wr0(v + K);\n" ++
    "    match s.rd0 with | ONE => s.wr0(ONE + 1) | _ => skip end;\n" ++
    "    let K = r.rd1 in\n    r.wr1(K)\n  method get(ONE) =\n    r.rd0 + ONE\n" ++
    "  schedule clk = [a; value get]\n") ==
  reprint ("design d\nclock clk\nmodule top : { value get : bits 8 -> bits 8 @clk }\n" ++
    "  reg r : bits 8 @clk = 1\n  reg s : bits 4 @clk = 0\n  mem m : [bits 2] bits 8 @clk = [1, 0x05#8]\n" ++
    "  rule a @clk =\n    let v = zext[8](slice[1,4](r.rd0)) in\n    r.wr0(v + 0x05#8);\n" ++
    "    (let m = s.rd0 in\n    if m == 1 then s.wr0(1 + 1));\n" ++
    "    let K = r.rd1 in\n    r.wr1(K)\n  method get(x) =\n    r.rd0 + x\n" ++
    "  schedule clk = [a; value get]\n")
-- A sub-module sees the constants of the modules around it, and a constant
-- may name one before it.
#guard reprint ("design d\nclock clk\nconst A = 0x2#4\nconst B = A\nmodule top : {}\n" ++
    "  const C = 4\n  inst q =\n    module q : {}\n      reg r : bits C @clk = B\n") ==
  "design d\nclock clk\nmodule top : {}\n  inst q =\n    module q : {}\n      reg r : bits 4 @clk = 0x2#4"

/-- A design with the bundle types `in2`, 4 bits, and `out`, 16, which has
an `in2` inside, an interface and a register of `out` and a register `s` of
8 bits, then `rest`. -/
def bundled (rest : String) : String :=
  "design d\nclock clk\ntype in2 = { hi : bits 3; flag : bool }\n" ++
    "type out = { a : bits 8; n : in2; z : bits 4 }\n" ++
    "module top : { value get : unit -> out @clk; action put : out @clk }\n" ++
    "  reg r : out @clk = out { z = 0x3, n = in2 { flag = 1, hi = 5 }, a = 7 }\n" ++
    "  reg s : bits 8 @clk = 0\n" ++ rest

/-- What `bundled` prints as, given the printed methods. -/
def bundledPrinted (methods : String) : String :=
  "design d\nclock clk\nmodule top : { value get : unit -> bits 16 @clk; action put : bits 16 @clk }\n" ++
    "  reg r : bits 16 @clk = 0x07b3#16\n  reg s : bits 8 @clk = 0x00#8\n" ++ methods

-- Bundles erase to bits, the first field the most significant: a
-- constructor of literals is the literal of their bits (`a` 7, then `n`,
-- `hi` 5 and `flag` 1, then `z` 3), a constructor the concatenation of its
-- fields in the order the type declares them, whatever the order written,
-- and a field the slice that holds it; a method's argument, a register's
-- read and an ascription have the bundle's type.
#guard reprint (bundled ("  method get(arg) =\n    r.rd0\n  method put(v) =\n" ++
    "    r.wr0(out { n = v.n, a = v.a + 1, z = (v : out).z })\n")) ==
  bundledPrinted ("  method get(arg) =\n    r.rd0\n  method put(arg) =\n" ++
    "    r.wr0(slice[8,8](arg) + 0x01#8 ++ slice[4,4](arg), slice[0,4](arg))")
-- Nested fields, a `let`'s variable of the type of its value, a nested
-- constructor, and a field written alone, the variable of its name.
#guard reprint (bundled ("  method get(arg) =\n    let x = r.rd0 in\n    let a = x.a in\n" ++
    "    out { z = x.z, a, n = in2 { hi = x.n.hi, flag = 0 } }\n  method put(v) =\n" ++
    "    s.wr0(zext[8](r.rd1.n.flag ++ v.z))\n")) ==
  bundledPrinted ("  method get(arg) =\n    let x = r.rd0 in\n    let a = slice[8,8](x) in\n" ++
    "    a ++ (slice[1,3](slice[4,4](x)) ++ 0x0#1) ++ slice[0,4](x)\n  method put(arg) =\n" ++
    "    s.wr0(zext[8](slice[0,1](slice[4,4](r.rd1)) ++ slice[0,4](arg)))")
-- A variable of a bundle type hides an instance of its name in `x.f`; one
-- of another type does not, and a call with arguments is a call.
#guard reprint (bundled ("  method get(arg) =\n    let r = r.rd0 in\n    out { a = r.a, n = r.n, z = 0 }\n" ++
    "  method put(s) =\n    let v = s.a in\n    s.wr0(v)\n  rule t @clk =\n" ++
    "    let s = s.rd0 in\n    s.wr0(s.rd1 + s)\n")) ==
  bundledPrinted ("  rule t @clk =\n    let s = s.rd0 in\n    s.wr0(s.rd1 + s)\n" ++
    "  method get(arg) =\n    let r = r.rd0 in\n    slice[8,8](r) ++ slice[4,4](r) ++ 0x0#4\n" ++
    "  method put(arg) =\n    let v = slice[8,8](arg) in\n    s.wr0(v)")

/-- A named module of one parameter, a one-element FIFO of `t`. -/
def fifoT : String :=
  "module fifo(t) : { value first : unit -> t @clk; action enq : t @clk }\n" ++
    "  reg data : t @clk = 0\n  method first(arg) =\n    data.rd0\n  method enq(x) =\n" ++
    "    data.wr0(x)\n"

/-- `fifoT` instantiated at `ty`, written out as instance `q` at the
indentation `ind`. -/
def fifoAt (ind q ty : String) : String :=
  s!"{ind}inst {q} =\n{ind}  module {q} : \{ value first : unit -> {ty} @clk; action enq : {ty} @clk }\n" ++
    s!"{ind}    reg data : {ty} @clk = 0\n{ind}    method first(arg) =\n{ind}      data.rd0\n" ++
    s!"{ind}    method enq(arg) =\n{ind}      data.wr0(arg)\n"

-- A named module is its instances written out, each its own module (named
-- as the instance), its parameters the types given: none, `name()`; one;
-- two, one a bundle; and a named module instantiating one defined before
-- it, with its own parameter. A call's result of a bundle type has fields,
-- `f.first.pc` as `f.first().pc`.
#guard reprint ("design d\nclock clk\nmodule tick() : { value get : unit -> bits 4 @clk }\n" ++
    "  reg n : bits 4 @clk = 1\n  method get(arg) =\n    n.rd0\n" ++
    "module top : {}\n  inst c = tick()\n  inst e = tick()\n") ==
  reprint ("design d\nclock clk\nmodule top : {}\n" ++
    "  inst c =\n    module c : { value get : unit -> bits 4 @clk }\n      reg n : bits 4 @clk = 1\n" ++
    "      method get(arg) =\n        n.rd0\n" ++
    "  inst e =\n    module e : { value get : unit -> bits 4 @clk }\n      reg n : bits 4 @clk = 1\n" ++
    "      method get(arg) =\n        n.rd0\n")
#guard reprint ("design d\nclock clk\ntype p = { pc : bits 4; ok : bool }\n" ++ fifoT ++
    "module pair(a, b) : { value get : unit -> b @clk }\n  inst q = fifo(a)\n" ++
    "  reg y : b @clk = 0\n  method get(arg) =\n    y.rd0\n" ++
    "module top : {}\n  inst x = pair(p, bits 2)\n  inst f = fifo(p)\n  reg s : bits 4 @clk = 0\n" ++
    "  rule r @clk =\n    s.wr0(f.first.pc);\n    f.enq(p { pc = 1, ok = f.first().ok })\n") ==
  reprint ("design d\nclock clk\nmodule top : {}\n" ++
    "  inst x =\n    module x : { value get : unit -> bits 2 @clk }\n" ++ fifoAt "      " "q" "bits 5" ++
    "      reg y : bits 2 @clk = 0\n      method get(arg) =\n        y.rd0\n" ++
    fifoAt "  " "f" "bits 5" ++ "  reg s : bits 4 @clk = 0\n" ++
    "  rule r @clk =\n    s.wr0(slice[1,4](f.first));\n    f.enq(0x1#4 ++ slice[0,1](f.first()))\n")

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
  "5:3: expected a declaration: `const`, `reg`, `mem`, `extern`, `inst`, `rule`, `method` or `schedule`, found `wire`"
#guard errorOf (withReg "  rule a @clk r.wr0(1)\n") ==
  "5:15: expected `when` or `=` and the rule's body, found `r`"
#guard errorOf (withReg "  rule a @clk when r.rd0 == 0 r.wr0(1)\n") ==
  "5:31: expected `=` and the rule's body, found `r`"
#guard errorOf (rule "    match r.rd0 with\n    | 1 => r.wr0(1)\n    | 0x01 => r.wr0(2)\n    end\n") ==
  "8:7: the pattern 0x01 is given twice"
#guard errorOf (rule "    match r.rd0 with\n    | _ => r.wr0(1)\n    | 2 => r.wr0(2)\n    end\n") ==
  "8:5: an arm after `| _ =>`, which is never taken"
#guard errorOf (rule "    match r.rd0 with\n    | 1 => r.wr0(1)\n") ==
  "8:3: expected `|` and an arm, or `end`, found `schedule`"
#guard errorOf (rule "    match r.rd0 with\n    end\n") == "6:5: a `match` without arms"
#guard errorOf (rule "    match r.rd0 with | 1 => r.wr0(1); r.wr0(2) end\n") ==
  "6:37: expected `|` and an arm, or `end`, found `;`"
#guard errorOf "design d\nconst A = 1\nconst A = 2\nmodule top : {}\n" ==
  "3:1: constant A is declared twice"
#guard errorOf (withReg "  const A = 1\n") ==
  "5:3: constant A comes after other declarations; a module's constants come first"
#guard errorOf "design d\nmodule top : {}\n  const A = 1\n  const A = 2\n" ==
  "4:3: constant A is declared twice"
#guard errorOf "design d\nconst A = 0x1#4\nmodule top : {}\n  reg r : bits A @clk = 0\n" ==
  "4:16: expected the width after `bits`, found the constant A, a value of 4 bits, 1#4"
#guard errorOf "design d\nmodule top : {}\n  reg r : bits N @clk = 0\n" ==
  "3:16: expected the width after `bits`, found `N`"
-- Bundles: their declarations, constructors and fields.
#guard errorOf "design d\ntype e = { a : bits 0 }\nmodule top : {}\n" ==
  "2:1: the bundle e has no bits; its fields have none together"
#guard errorOf "design d\ntype e = { a : unit }\nmodule top : {}\n" ==
  "2:16: the field a is of type unit; a field is bits n, bool or a bundle"
#guard errorOf "design d\ntype e = { a : bool; a : bool }\nmodule top : {}\n" ==
  "2:22: the field a of e is declared twice"
#guard errorOf "design d\ntype e = { a : bool }\ntype e = { b : bool }\nmodule top : {}\n" ==
  "3:1: type e is declared twice"
#guard errorOf "design d\ntype e = { a : f }\nmodule top : {}\n" ==
  "2:16: unknown type f; a type is `unit`, `bool`, `bits n` or a bundle's name"
#guard errorOf (bundled "  reg t : bits out @clk = 0\n") ==
  "8:16: expected the width after `bits`, found the type out; a width is a number"
#guard errorOf (bundled "  reg t : out @clk = out { a = 1, n = in2 { hi = 9, flag = 0 }, z = 0 }\n") ==
  "8:50: 9 does not fit in 3 bits"
#guard errorOf (bundled "  reg t : out @clk = out { a = 1, n = in2 { hi = 0x1#4, flag = 0 }, z = 0 }\n") ==
  "8:50: type mismatch in the field hi: expected bits 3, found bits 4"
#guard errorOf (bundled "  method get(arg) =\n    out { a = 1, z = 2 }\n") ==
  "9:5: the constructor of out does not give its field n; it gives every field"
#guard errorOf (bundled "  method get(arg) =\n    out { a = 1, a = 2 }\n") ==
  "9:18: the field a of out is given twice"
#guard errorOf (bundled "  method get(arg) =\n    out { b = 1 }\n") ==
  "9:11: out has no field b; its fields are a, n and z"
#guard errorOf (bundled "  method get(arg) =\n    foo { a = 1 }\n") ==
  "9:5: unknown type foo; a constructor names a bundle type"
#guard errorOf (bundled "  method get(arg) =\n    let v = s.rd0 in\n    v.a\n") ==
  "10:5: `.a` of a value of type bits 8, which is not a bundle; only a bundle has fields"
#guard errorOf (bundled "  method get(arg) =\n    (s.rd0 + 1).a\n") ==
  "9:17: `.a` of a value of type bits 8, which is not a bundle; only a bundle has fields"
#guard errorOf (bundled "  method get(arg) =\n    (r.rd0).q\n") ==
  "9:13: out has no field q; its fields are a, n and z"
#guard errorOf (bundled "  method get(arg) =\n    r.rd0.a.b\n") ==
  "9:5: `.b` of a value of type bits 8, which is not a bundle; only a bundle has fields"
-- Named modules: what an instance names, how many types it gives, and what
-- a parameter is, a whole type. An error inside an instance is where the
-- named module says it.
#guard errorOf "design d\nclock clk\nmodule top : {}\n  inst q = nope()\n" ==
  "4:12: unknown module nope; the design defines no named modules"
#guard errorOf ("design d\nclock clk\n" ++ fifoT ++ "module top : {}\n  inst q = fofo(bits 1)\n") ==
  "10:12: unknown module fofo; the named modules are fifo"
#guard errorOf ("design d\nclock clk\n" ++ fifoT ++ "module top : {}\n  inst q = fifo(bits 1, bits 2)\n") ==
  "10:12: fifo takes 1 type parameter, t, and 2 are given"
#guard errorOf ("design d\nclock clk\n" ++ fifoT ++ "module top : {}\n  inst q = fifo()\n") ==
  "10:12: fifo takes 1 type parameter, t, and 0 are given"
#guard errorOf "design d\nclock clk\nmodule m() : {}\nmodule top : {}\n  inst q = m(bool)\n" ==
  "5:12: m takes no type parameters, and 1 is given"
#guard errorOf "design d\nclock clk\nmodule m(a, b) : {}\nmodule top : {}\n  inst q = m(bool)\n" ==
  "5:12: m takes 2 type parameters, a and b, and 1 is given"
#guard errorOf "design d\nclock clk\nmodule m(t) : {}\n  reg r : bits t @clk = 0\nmodule top : {}\n" ==
  ("4:16: expected the width after `bits`, found the type parameter t; a parameter stands for " ++
    "a whole type, `t`, and a width is a number")
#guard errorOf "design d\nclock clk\nmodule m(t) : {}\n  reg r : t @clk = t { a = 1 }\nmodule top : {}\n" ==
  "4:20: t is a type parameter; a constructor names a bundle type"
#guard errorOf "design d\nclock clk\nmodule m(t, t) : {}\nmodule top : {}\n" ==
  "3:13: the type parameter t is declared twice"
#guard errorOf "design d\nclock clk\nmodule m() : {}\nmodule m() : {}\nmodule top : {}\n" ==
  "4:1: module m is defined twice"
#guard errorOf "design d\nclock clk\nmodule m() : {}\n  inst q = n()\nmodule n() : {}\nmodule top : {}\n" ==
  "4:12: unknown module n; the design defines no named modules"
#guard errorOf ("design d\nclock clk\nmodule m(t) : {}\n  reg r : t @clk = 0x1#4\n" ++
    "module top : {}\n  inst a = m(bits 4)\n  inst b = m(bits 8)\n") ==
  "4:20: type mismatch in the initial value of r: expected bits 8, found bits 4"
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
#guard errorOf (rule "    r.wr0(zext[8](r.rd0 && r.rd1))\n") ==
  "6:19: type mismatch in the operands of `&&`: expected bits 1, found bits 8"
#guard errorOf (rule "    if r.rd0 || 1 then skip\n") ==
  "6:8: type mismatch in the operands of `||`: expected bits 1, found bits 8"
#guard errorOf (withReg "  rule a @clk when r.rd0 =\n    skip\n") ==
  "5:20: type mismatch in the condition: expected bits 1, found bits 8"
#guard errorOf (rule "    match r.rd0 with | 0x1#4 => skip | _ => skip end\n") ==
  "6:24: type mismatch in the operands of `==`: expected bits 8, found bits 4"
#guard errorOf (rule "    r.wr0(match r.rd1 with | 1 => 3 end)\n") ==
  "6:11: a `match` without `| _ =>` does nothing when no arm matches, so its arms are of type unit, not bits 8"
#guard errorOf (rule "    if r.rd0 then skip\n") ==
  "6:8: type mismatch in the condition: expected bits 1, found bits 8"
#guard errorOf (rule "    r.rd0\n") ==
  "6:5: type mismatch in the body of rule a: expected unit, found bits 8"
#guard errorOf "design d\nclock clk\nmodule top : {}\n  reg r : bits 8 @clk = 0x0#4\n" ==
  "4:25: type mismatch in the initial value of r: expected bits 8, found bits 4"
#guard errorOf (rule "    let x = abort in\n    skip\n") ==
  "6:13: the type of `abort` is not known here; give it one, `(abort : bits n)`"
#guard errorOf (rule "    let x = 3 in\n    skip\n") ==
  "6:13: literal 3 has no width here; write it with one, 3#w"
#guard errorOf (rule "    r.wr0(r.rd0 >> 1)\n") ==
  "6:20: literal 1 has no width here; write it with one, 1#w"
#guard errorOf (rule "    if 1 == 2 then skip\n") ==
  "6:10: the operands of `==` have no width here; write one of them with one, as 1#w, or (e : bits w)"
#guard errorOf (rule "    r.wr0(0x1ff)\n") == "6:11: 511 does not fit in 8 bits"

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

/-! ## Extern arguments

An extern instance's arguments (`Module.extern`, `ExternArgs`) print after
its interface: the first, `image`, as `= contents`, the others as `with
name = value`; nothing for none, so that the declarations of the externs
that take none print as they always did. -/

namespace externArgs

/-- An extern with a number argument, `with depth = 4`, then another. -/
def design : Design where
  name := "args"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top :=
    .node' (.noMethods [] (Body.singleClock "clk" []))
      (.cons "f" (.extern "fifo" (Externs.Tick.iface "clk") [("depth", .nat 4), ("width", .nat 8)])
        (.cons "g" (.extern "tick" (Externs.Tick.iface "clk") []) .nil))

#guard design.toString.contains
  "  extern f = fifo : { value count : unit -> bits 32 @clk }\n      with depth = 4 with width = 8\n"
#guard design.toString.contains "\n  extern g = tick : { value count : unit -> bits 32 @clk }"
-- It reads back, arguments in order.
#guard match reparse design with
  | .ok d => d.toString == design.toString &&
      d.externs.map (·.2.2.2) == [[("depth", .nat 4), ("width", .nat 8)], []]
  | .error _ => false

-- An image printed in the sparse form: values without a width, the
-- addresses in order, each once, without the zeros.
#guard (ExternArg.prettyImage [(3, 0x10), (0, 0xa20), (5, 0), (3, 0x11)]).pretty 80 ==
  "[default 0; 0: 0xa20, 3: 0x11]"
#guard (ExternArg.prettyImage []).pretty 80 == "[]"
#guard (Module.externLine "rom" "x" .empty [("image", .image [(1, 2)])]).pretty 80 ==
  "extern rom = x : {} = [default 0; 1: 0x2]"
#guard (Module.externLine "rom" "x" .empty [("n", .nat 1), ("image", .image [])]).pretty 80 ==
  "extern rom = x : {} with n = 1 with image = []"

-- An image needs the widths of the memory the extern keeps, which the
-- library gives for its externs that keep one; for any other it is an
-- error at the image.
#guard errorOf ("design d\nclock clk\nmodule top : {}\n" ++
    "  extern t = tick : { value count : unit -> bits 32 @clk } = [1, 2]\n") ==
  "4:62: t = tick takes no image: the library has no extern tick with this interface that keeps a memory"
#guard errorOf ("design d\nclock clk\nmodule top : {}\n" ++
    "  extern t = tick : { value count : unit -> bits 32 @clk } with n = 1 with n = 2\n") ==
  "4:76: the argument n is declared twice"

end externArgs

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
