<!-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Tuna: a core language for rule-based hardware

Tuna is the core intermediate representation of a Kôika-style hardware
language. A front end compiles a richer surface language to it; backends
compile it to RTL and to simulators; the Lean development proves things
about it. This note is the specification the Lean code follows. The
sources are, in order of influence:

- Bourgeat, Pit-Claudel, Chlipala, Arvind. *The Essence of Bluespec*
  (PLDI 2020). Registers with ports, rules, explicit schedules, the log
  semantics (its Figure 2), the one-rule-at-a-time (ORAAT) theorem, and
  the compilation to circuits. Called **Kôika** below.
- Bourgeat, Liu, Chlipala, Arvind. *Making Concurrent Hardware
  Verification Sequential* (PLDI 2025). Modules as denotations, value and
  action methods, at most one action per instance per rule, refinement as
  the correctness notion. Called **Fjfj** below.
- Pit-Claudel et al. *Effective Simulation and Debugging for a High-Level
  Hardware Language using Software Compilers* (ASPLOS 2021, Cuttlesim).
  What a simulator wants from the IR: static footprints, explicit aborts,
  a fixed evaluation order.
- The Bluespec reference guide, for clocks, resets and wires.

## Goals and non-goals

The IR has to be:

1. **Small and obvious.** One syntax, a handful of constructors, no
   feature that a front end can desugar.
2. **Intrinsically typed.** An action's Lean type says what it returns and
   which instances and variables it may touch. Interpreters are total
   functions; the only failure is the semantic one, a rule aborting.
3. **Compositional.** A module's meaning is built from the meanings of its
   sub-instances, never from their syntax (Fjfj). This is what lets a
   sub-module be replaced by a specification and what makes the
   refinement congruence theorem statable.
4. **Cycle-accurate when asked.** The same tree also has Kôika's log
   semantics, with ports, schedules, clocks and resets, which is what RTL
   and simulators implement.
5. **Formalizable.** Everything is a plain inductive or structure over
   `BitVec`, so `decide`, `simp`, `omega` and `bv_decide` apply.

Not in the core, by design: structs, enums, arrays and other type
structure (a front end lays them out as bits; an array of state is a
memory, below); mutable local variables (`set`, front end SSA-converts);
internal functions (front end inlines); wires (see *Why no wires*);
generics and parametric modules (the front end instantiates them);
surface syntax, macros, elaborators.

## Syntax

### Types and values

```
Ty      ::= bits n                          Ty.denote (bits n) = BitVec n
unit    := bits 0        bool := bits 1
```

Primitive operators are indexed families so their result type is
determined by the operand types:

```
Unop  σ τ      : not | zext w | sext w | slice lo len | repeat k
Binop σ₁ σ₂ τ  : and | or | xor | add | sub | mul | shl | lshr | ashr
               | concat | eq | ult | ule | slt | sle | sel
```

### Interfaces, scopes, registers, memories

An **interface** is what a rule may call on an instance: *value* methods
observe state, *action* methods change it. Every method has a clock.

```
structure ValueSig  where name : String; arg : Ty; ret : Ty; clock : String
structure ActionSig where name : String; arg : Ty;          clock : String
structure Interface where values : List ValueSig; actions : List ActionSig
```

A **scope** is the list of instances a module body can see, with their
names and interfaces: `Scope := List (String × Interface)`. Instances are
referred to by position (`Fin S.length`), like variables.

A **register** is one of the two built-in modules. It has Kôika's four
methods; `rd0`/`rd1` are value methods, `wr0`/`wr1` action methods, all
on the register's clock.

```
structure Reg where
  ty    : Ty
  clock : String
  reset : Option String      -- name of a reset signal, if the register has one
  init  : ty.denote          -- simulation initial value, and the reset value
```

A **memory** is the other: `2 ^ addr` entries of `data` bits. It is
built in, rather than left to a front end as registers or to an extern,
because memories are performance-critical and must compile to a real
array (a block RAM), not to a register per entry, and because its
semantics has to say what such an array can do in a cycle (see the cycle
semantics: per-address state and forwarding, whole-memory conflicts, one
write per port per cycle).

```
structure Mem where
  addr  : Nat                        -- address width: 2 ^ addr entries
  data  : Nat                        -- entry width
  clock : String
  init  : BitVec addr → BitVec data  -- simulation initial contents
Mem.mk' addr data (v : BitVec data) (clock := "clk")   -- every entry v

Mem.iface m:
  values  rd0, rd1 : bits addr → bits data
  actions wr0, wr1 : bits (addr + data)      -- address ++ data, address high
Mem.splitWrite : BitVec (addr + data) → BitVec addr × BitVec data
  -- (extractLsb' data addr, setWidth data); splitWrite (a ++ d) = (a, d)
```

A write takes one argument because a method takes one; the address is
in the high bits. A memory has no reset: block RAMs have none, and a
design that needs its memory cleared writes a rule that clears it.

### Actions

Variables are de Bruijn indices into a typed context that also carries
names, so printing is exact: `Ctx := List (String × Ty)`,
`Var : Ctx → Ty → Type` with `here`/`there`.

```
inductive Action (S : Scope) : Ctx → Ty → Type
  | const      (v : τ.denote)                                   : Action S Γ τ
  | var        (x : Var Γ τ)                                    : Action S Γ τ
  | abort                                                       : Action S Γ τ
  | let_       (x : String) (e : Action S Γ σ)
               (body : Action S ((x, σ) :: Γ) τ)                : Action S Γ τ
  | seq        (a : Action S Γ unit) (b : Action S Γ τ)         : Action S Γ τ
  | ite        (c : Action S Γ bool) (t e : Action S Γ τ)       : Action S Γ τ
  | unop       (op : Unop σ τ) (a : Action S Γ σ)               : Action S Γ τ
  | binop      (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
               (b : Action S Γ σ₂)                              : Action S Γ τ
  | callValue  (i : Fin S.length) (m : Fin (S[i].2.values.length))
               (arg : Action S Γ (S[i].2.values[m].arg))        : Action S Γ (S[i].2.values[m].ret)
  | callAction (i : Fin S.length) (m : Fin (S[i].2.actions.length))
               (arg : Action S Γ (S[i].2.actions[m].arg))       : Action S Γ unit
```

`skip` is `const 0#0`. Kôika's `r.rd_p` and `r.wr_p(a)` are `callValue`
and `callAction` on a register instance. A memory's `m.rd_p(a)` is a
`callValue` with the address, and `m.wr_p(a, d)` a `callAction` with
`a ++ d`; the helpers `Action.memRd p i a` and `Action.memWr p i a d`
build them, taking the types of `a` and `d` from the memory's read
method, so constants need no widths. Evaluation order is left to right,
arguments before the call, as in Kôika; there is no other order.

### Modules

A module body is rules, method bodies and a schedule, over a scope:

```
structure Rule (S) where name : String; clock : String; body : Action S [] unit

inductive SchedItem (S : Scope) (I : Interface) (n : Nat)   -- n: the module's number of rules
  | rule   (i : Fin n)                -- one of this module's rules
  | inst   (j : Fin S.length)         -- the whole schedule of sub-instance j, for this clock
  | value  (m : Fin I.values.length)  -- the environment reads value method m here (top module only)
  | action (m : Fin I.actions.length) -- the environment may call action method m here (top module only)

structure Body (S : Scope) where
  iface    : Interface
  rules    : List (Rule S)
  values   : (m : Fin iface.values.length) →
               Action S [("arg", iface.values[m].arg)] iface.values[m].ret
  actions  : (m : Fin iface.actions.length) →
               Action S [("arg", iface.actions[m].arg)] unit
  schedule : String → List (SchedItem S iface rules.length)   -- per clock
```

Modules form a tree indexed by interface, so a child's interface matches
the parent's scope by construction:

```
inductive Module : Interface → Type
  | reg    (r : Reg)                                             : Module r.iface
  | mem    (m : Mem)                                             : Module m.iface
  | extern (name : String) (I : Interface) (args : ExternArgs)  : Module I
  | node   (body : Body S) (children : (j : Fin S.length) → Module (S[j].2))
                                                                 : Module body.iface
```

`extern` is an instance whose meaning comes from the environment: an
external combinational function (one value method, no state), a vendor
RAM with behaviour `mem` does not cover, a clock-domain crossing
primitive, a simulation model such as a memory controller, or an
axiomatic specification. It is bound by its name, not by a Lean
identifier, so that a design file can name it (*Externs*). Its arguments
say which instance of the extern it is:

```
inductive ExternArg | nat (n : Nat) | image (entries : List (Nat × Nat))
abbrev ExternArgs := List (String × ExternArg)     -- by name, in order
```

none for most externs, and for a RAM or a ROM its initial contents, an
image (the entries that do not hold 0, by address), so that the meaning an
oracle gives an instance can depend on them (`Oracle.denot name I args`).
An extern says which arguments it takes (`Extern.checkArgs`); one given
arguments it does not take is unbound, as one of an unknown name or
interface is, and `tuna check` says so (*Externs*). `Module.regs`,
`Module.mems`, `Module.externs` (with each instance's arguments) and
`Module.rules` list the tree's leaves and rules with their paths.

A **design** is the global clock and reset declarations plus the top
module. The top module's interface is the design's I/O: value methods
are outputs, action methods inputs.

```
inductive ResetKind | sync | async
structure ResetDecl where name : String; clock : String; kind : ResetKind
structure Design where
  name   : String
  clocks : List String
  resets : List ResetDecl
  iface  : Interface
  top    : Module iface
```

## Concrete syntax

The concrete syntax is what `Tuna.Concrete.Pretty` prints, and
`Tuna.Concrete.Parse` and `Tuna.Concrete.Elab` read it back: `Design.parse`
takes a text to a `Design`, through an untyped surface syntax
(`Tuna.Concrete.Surface`) whose nodes carry the
line and column errors are reported at. In brief, braces and brackets
for the optional and repeated, `--` for remarks:

```
design   ::= 'design' name { 'clock' name | 'reset' name ':' ('sync' | 'async') clock | const
                           | bundle }
             { named } 'module' name ':' iface decls
named    ::= 'module' ident '(' [ ident { ',' ident } ] ')' ':' iface decls
                                        -- a named module and its type parameters
const    ::= 'const' ident '=' lit      -- a named constant, in scope after it
bundle   ::= 'type' ident '=' '{' field { ';' field } '}'   -- a bundle type, in scope after it
field    ::= ident ':' type             -- bits n, bool or a bundle
iface    ::= '{' [ sig { ';' sig } ] '}'
sig      ::= 'value' name ':' type '->' type clock | 'action' name ':' type clock
type     ::= 'unit' | 'bool' | 'bits' nat | ident   -- ident: a bundle or a type parameter
clock    ::= '@' name
decls    ::= { const } { decl }         -- one per line, at one column
decl     ::= 'reg' name ':' type clock '=' ( lit | ctorlit ) [ 'reset' name ]
           | 'mem' name ':' '[' type ']' type clock [ '=' contents ]
           | 'extern' name [ '=' name ] ':' iface [ '=' contents ] { 'with' ident '=' arg }
                                        -- instance name = oracle's name; its arguments
           | 'inst' name '=' 'module' name ':' iface decls   -- the two names agree
           | 'inst' name '=' ident '(' [ type { ',' type } ] ')'  -- a named module
           | 'rule' name clock [ guard ] '=' block
           | 'method' name '(' ident ')' [ guard ] '=' block
guard    ::= 'when' expr                -- if expr then block else abort
arg      ::= num | contents             -- a number, or an image
           | 'schedule' name '=' '[' [ item { ';' item } ] ']'
item     ::= name | 'inst' name | 'value' name | 'action' name
block    ::= stmt { ';' stmt }          -- see the layout rules
stmt     ::= 'let' ident '=' expr 'in' block    -- the body is the rest of the block
           | 'if' expr 'then' branch [ 'else' branch ]
           | expr
branch   ::= block                      -- starting a line of its own
           | expr                       -- on the line of `then` or `else`
           | stmt                       -- an `if`, after `else`: a chain
expr     ::= operand { binop operand }  -- by precedence, below
operand  ::= atom { '[' block ']' | '.' ident }   -- a[b] is sel; e.f a field
atom     ::= lit | 'skip' | 'abort' | ident
           | name '.' ident [ '(' [ block [ ',' block ] ] ')' ]   -- a call
           | unop '(' block ')' | '(' block [ ':' type ] ')'
           | 'match' expr 'with' { '|' pat '=>' branch } 'end'
           | ident '{' fieldval { ',' fieldval } '}'      -- a bundle's constructor
fieldval ::= ident [ '=' block ]        -- f alone is f = f
ctorlit  ::= ident '{' ident '=' ( lit | ctorlit ) { ',' ident '=' ( lit | ctorlit ) } '}'
pat      ::= lit | '_'                  -- the value's width, unless the literal has one
unop     ::= 'not' | 'zext' '[' nat ']' | 'sext' '[' nat ']' | 'repeat' '[' nat ']'
           | 'slice' '[' nat ',' nat ']'
binop    ::= '*' | '+' | '-' | '<<' | '>>' | '>>>' | '++'
           | '==' | '!=' | '<u' | '<=u' | '>u' | '>=u' | '<s' | '<=s' | '>s' | '>=s'
           | '&' | '^' | '|' | '&&' | '||'
contents ::= lit                        -- every entry
           | '[' [ lit { ',' lit } ] ']'          -- from address 0, the rest 0
           | '[' 'default' lit ';' nat ':' lit { ',' nat ':' lit } ']'   -- by address
           | 'file' string              -- an image file: .hex, .bin or .mif
lit      ::= num [ '#' nat ] | 'tt'     -- 42, 0x2a, 0b101, 0x2a#8
           | ident                      -- a constant
nat      ::= num | ident                -- a number without a width, or a constant that is one
string   ::= '"' { any character but '"' and a line break } '"'
name     ::= ident { '.' ident }        -- q.valid, as flattening names things
```

Comments run from `//` to the end of the line. `let in if then else
abort skip tt not zext sext slice repeat match with end` are reserved; the other
keywords (`reg`, `rule`, `clock`, `type`, ...) only start declarations, and are
names everywhere else. Tabs are an error.

**Operators.** Infix operators bind by precedence, all of them
left-associative, from the tightest to the loosest:

| Precedence | Operators |
| --- | --- |
| 10 | `*` |
| 9 | `+` `-` |
| 8 | `<<` `>>` `>>>` |
| 7 | `++` |
| 6 | `==` `!=` `<u` `<=u` `>u` `>=u` `<s` `<=s` `>s` `>=s` |
| 5 | `&` |
| 4 | `^` |
| 3 | `\|` |
| 2 | `&&` |
| 1 | `\|\|` |

Unary operators, calls, `a[b]`, literals, variables and parenthesized
actions bind tighter than any, so `a ++ b ++ c` is `(a ++ b) ++ c` and
`x == 0 & y <u 3` compares first. The parser and the printer share the
table (`Surface.precedence`, one definition): the parser reads by
precedence climbing, and the printer writes the fewest parentheses, an
operand that is an infix operation getting them only if its operator binds
looser than its parent's, or as tightly and it is the right operand. Some
operators are sugar, read as the core operations they stand for, which is
what `tuna print` writes: `a != b` is `not(a == b)`; `a >u b`, `a >=u b`,
`a >s b` and `a >=s b` are `b <u a`, `b <=u a`, `b <s a` and `b <=s a`
(so the right operand is evaluated first); `&&` and `||` are `&` and `|`
on bool operands, a type error on wider ones, at a lower precedence.

**Sugar.** Besides those operators, some forms are sugar: the parser or
the elaborator reads them as the core forms they stand for, and `tuna
print` writes the core form, so that a sugared file elaborates to the
design its print does, and printing stays the one way of writing a
design. A rule's or a method's guard, `rule r @clk when c = body`, is `if
c then body else abort` (on one line if it fits, `else abort` on the last
otherwise). A `match`,

```
match e with
| 0x0#4 => a
| 1 => b
| _ => c
end
```

is `let m = e in if m == 0x0#4 then a else if m == 1 then b else c`: the
value is bound once (and not at all when it is a variable, which is
matched as it is; the name is `m`, or `m_1`, … if the arms use `m`), a
pattern is a literal, of the value's width if it has none, or `_`, the
default, which only the last arm may be, and a pattern given twice (by its
value) is an error. Without `_` the chain ends without `else`, as `if c
then x` does, which only arms of type `unit` can; the elaborator says so
of others (`Surface.Expr.unmatched`). A `match` is an expression, ended by
`end`, wherever one may be.

A named constant, `const NAME = lit`, is declared at the design's level
(among its clocks and resets) or first in a module, before its other
declarations, and is in scope from there on: in the design, in a module
and the modules inside it, a module's constants hiding the design's and
any variable (a `let`'s, a method's argument) hiding a constant of its
name. A literal with a width (`const OUT_PORT = 0xffff#16`) is a value,
usable wherever a literal is; one without (`const W = 16`) also wherever
a number is, a width (`bits W`), a slice's or an operator's parameter
(`slice[0,W]`, `zext[W]`), and as a literal it takes its width from where
it is used. The parser substitutes them, which needs no types: a name in
an expression is a variable if one of that name is in scope, and
otherwise the constant if there is one. A constant declared twice at one
level, a module's after its other declarations, and a value where a
number is needed are errors.

A *bundle* is a type with named fields, declared at the design's level
among its clocks, resets and constants: `type decoded = { pc : bits 16;
opg : bits 4; …; epoch : bool }`. It erases to `bits` of the sum of its
fields' widths, the first field the most significant, so the IR never sees
it: a field is `bits n`, `bool` or another bundle (erased in turn), not
`unit`, and a bundle of 0 bits, a field declared twice and a type declared
twice are errors. A bundle is a type wherever one is written: a method's
argument or result, a register, an ascription `(e : decoded)`. Its
constructor, `decoded { pc = e₁, opg = e₂, … }`, gives every field once,
by name, in any order, and is `(e₁ : bits 16) ++ (e₂ : bits 4) ++ …` in the
order of the declaration, ascribed `decoded` (a field written alone,
`decoded { pc = p, opg, … }`, is the variable or constant of its name); a
register's initial value is a literal of the bundle's width or a
constructor of literals, the literal of their bits. The field access
`e.opg` is `slice[lo,len](e)` at the field's position (`e.a.b` a slice of
a slice), which needs the type of `e`: the elaborator keeps the type as
written beside the IR's for a variable (from its `let`'s value or its
method's signature), a method's result (a register's `rd0` and `rd1`,
the register's type), a field, an ascription or a constructor, and through
`let`, `;` and `if`. `x.f` and `q.m.f` are written as names, which the
elaborator reads as a variable's fields when `x` is a variable of a bundle
type (or of another and no instance is called `x`), and otherwise as the
call of the longest dotted prefix that names an instance and then fields of
its result. Everywhere else a bundle is its bits: compared, concatenated,
written. A missing, unknown or repeated field of a constructor, an unknown
field and a field of a value whose type is not known to be a bundle are
errors at the field or the constructor; `tuna print` writes the core,
slices and concatenations, as for the other sugar.

A *named module* is defined once at the design's level, after its
clocks, resets, constants and bundles and before the top module, with
type parameters: `module fifo(t) : { value first : unit -> t @clk; action
enq : t @clk; … }` and then its declarations, as an inline module's,
where `t` is a type (a register's, a method's argument or result, an
ascription's). `inst q = fifo(bits 17)` instantiates it, and `inst d =
fifo(decoded)` again; a module without parameters is `module tick() :`
and `inst c = tick()`, the parentheses always written, which is how the
top module, `module top :`, the last, is told from the others. A
parameter stands for a whole type, `bits n`, `bool`, `unit` or a bundle,
and is not a width: `bits t` is an error, as widths are numbers and not
expressions over parameters. The parser reads the named module again for
each instance, in the scope of its definition (the design's constants and
bundles, the named modules defined before it, which it may instantiate),
its parameters standing for the types given, so each instance is a module
of its own, named as the instance, exactly the inline `inst q = module q :
{…}` it stands for, which is what `tuna print` writes; the IR shares
nothing between instances. A named module is read once where it is
defined too, to report what is wrong with its text whether or not it is
instantiated. Errors: an unknown module (or one defined after the module
that instantiates it), a wrong number of types, a module defined twice, a
parameter declared twice, a parameter used as a width or as a
constructor's bundle; an error of elaboration inside an instance is
reported where the named module's text says it, without the instance.

**Layout.** Whitespace is insignificant except where the printer uses
indentation to say where something ends, and there the parser reads it
the same way:

- A *block* (a body, a branch on lines of its own, a `let`'s body) has
  the column of its first statement. A statement after `;` continues
  the block if it starts a line at that column, and otherwise belongs to
  an enclosing block: `if c then x;` and then `y` at the `if`'s column
  runs `y` after the `if`, and `y` under `x` runs it in the branch.
  Between parentheses, brackets and a call's parentheses a `;` always
  continues the innermost block, since nothing outside can claim it.
- A branch on the line of its `then` or `else` is one expression, or
  after `else` an `if`, which makes an `else if` chain; so is an arm of a
  `match` on the line of its `=>`, where it may also be an `if`.
- A `|` followed by a pattern and `=>` starts the next arm of a `match`,
  and is not the operator: `| 2 => a | b | _ => c` has two arms, the
  first `a | b`. An arm may therefore be on the line of the one before.
- An `else` that starts a line belongs to the innermost open `if` whose
  line starts at or before the `else`'s column; one in the middle of a
  line, to the innermost `if`. So `if a then`, an indented `if b then x`,
  and `else y` at the column of the first gives `y` to `a`.
- A module's declarations are the lines at the column of its first one,
  deeper than the line of `module`; a line further left ends it.

To make this hold of everything it prints, the printer lays statements
out one per line wherever they are: the breaks between statements (after
`;`, after `in`, around a branch that is a statement) are hard line
breaks that no enclosing group flattens, so a statement inside an
expression is on lines of its own, `(let x = e in` and the body on the
next line. Only expressions wrap.

**Types.** Elaboration is bidirectional: an action is checked against
the type its position requires where there is one (a call's argument, a
condition, a body, a branch, the other operand of an operator whose
operands have one type) and otherwise synthesizes it. A literal without
`#w`, decimal, hexadecimal or binary, takes the width its position
requires: the other operand's of an operator whose operands have one type
(a comparison among them), an argument's (`r.wr0(r.rd0 + 1)`, `q.enq(0)`),
a register's initial value or a memory's entry, a condition's or an
operand of `&&` or `||` (bool, `0` or `1`), a `match` pattern (the
value's), the other branch's of an `if`. Where none is required a binary
one has as many bits as digits, `0b101` three, as in the Kôika paper, and
any other is an error at the literal, `literal 1 has no width here; write
it with one, 1#w`, or at the operator when neither of its operands has a
width (`1 == 2`); a `let`'s value is not typed by the uses of its
variable, so `let x = 1 in` is an error too. A call with two
arguments, `rf.wr0(a, d)`, passes `a ++ d`, one argument's width giving
the other's (both constants: a memory's address and entry). `abort` has
every type, so where none is required it is written `(abort : bits 8)`,
and the printer does so (`Action.synth`). Errors say where, and what: an
unknown name with what is in scope, a mismatch with both types, a missing
or extra argument, method body or declaration. A name given twice is an
error where it is looked up (an instance, a rule, a method, a clock's
schedule); a clock or a reset declared twice is not, since the IR holds
the design as written, and is a problem (*Well-formedness*) that `tuna
check` reports, as for a design written in Lean.

**Extern arguments.** An extern instance's arguments follow its
interface: `= contents`, written as a memory's contents, is its argument
`image` (`extern rom = bram : {…} = file "cpu.mif"`), and `with name =
value` each other, a number or contents, in the order of the IR's list. An
image is read for the widths of the memory the extern keeps, which the
library's extern says (`Externs.imageWidths?`): a value wider than a word,
an address past the last, or the errors of an image file, are errors of
elaboration, and so is an image on an extern that keeps no memory, whose
widths nothing gives. Whether the extern takes the arguments is `tuna
check`'s to say, as for every other reason an extern is unbound. The IR
keeps an image as its entries, and the printer writes it in the sparse form
with values without a width, which the extern's words give: `= [default 0;
0: 0xa20, 1: 0x10004030]`, or `= []`; an instance without arguments prints
as before. The arguments print on the line of the interface if they fit
and otherwise on lines of their own below it, indented, which the parser
reads as the same declaration.

**Memories.** A memory's initial contents, a function in the IR, are
written after `=`: one value when every entry holds it (`= 0x00#8`);
the entries in address order, `= [0x00#8, 0x03#8, 0x06#8, 0x09#8]`, an
entry not listed holding 0; or sparsely, a value for every entry but
those listed by address, `= [default 0xbe#8; 3: 0x10#8, 300: 0x22#8]`,
each address a number without a width, below the number of entries and
given once; or as the image of a file, `= file "rom.hex"`, its path
relative to the directory of the design file. Without `=` a memory holds
zeros. The image files (`Tuna.MemFile`) are those Verilog's `$readmemh`
reads (`.hex`: words of hexadecimal digits, `//` and `/* … */` comments,
`_` in a word ignored, `@hhhh` moving to an address, every address not
written 0), `$readmemb` (`.bin`, the same in binary digits) and Altera's
MIF (`.mif`: `WIDTH = w;`, `DEPTH = d;`, `ADDRESS_RADIX = r;` and
`DATA_RADIX = r;` in any order, the radixes `HEX`, `DEC`, `BIN`, `OCT`
and `UNS` in any case, then `CONTENT BEGIN`, entries `a : v;` and `[lo..hi]
: v;`, and `END;`, with `--` and `% … %` comments), by the file's
extension. The reader takes the memory's widths: a word wider than an
entry, an address past the last entry, a MIF whose `WIDTH` is not the
entry's width or whose `DEPTH` is more than the entries, a word that is
not one and a comment that does not end are errors that name the file and
its line (`tuna: d.tuna:4:39: rom.hex:2: the word 1ff does not fit in 8
bits`), as is a file that cannot be read. The IR keeps the contents and not
the file, so `tuna print` writes a memory read from a file as it writes
any other, by its entries in the list or the sparse form below; `MemFile.toHex`
writes an image back as a `.hex` file that the reader reads as it was. The
printer enumerates the
contents (`Mem.image`) and writes one value if every entry holds it, and
otherwise the shorter on one line of the list without the zeros at the
end and the sparse form with the most common value (the smallest of
several), the list on a tie, so a large memory with a few entries set
prints in a few lines and exactly. Every memory the backends support,
up to `2 ^ 20` entries, prints exactly; the elaborator refuses a larger
one, with the backends' message (*Agreement*), and `tuna print` refuses a
design with one, so no text the printer gives reads back as another
design (the library's printer writes such a memory as its entry 0, which
the elaborator refuses).

**Scope order.** A module's instances print in the order of its scope,
which is what positions refer to and what states, logs and SystemVerilog
are laid out by; the parser makes the scope of the declarations in the
order written.

**The round trip.** For every design whose names are identifiers and not
reserved, unique where they are looked up (instances of a module, rules
of a module, methods of an interface), and whose schedules are on its
declared clocks, printing, parsing and elaborating gives a design that
prints the same and does the same (a memory of more than `2 ^ 20` entries
does not print, *Agreement*). It is not always the same term: a sequence
parses nested to the right, and a method's argument and shadowed
variables keep the names they print with. `Test/Parse.lean` checks this of every example and of
every example flattened (the same text, the same cycles and kernel firings
in both modes, problems, lints, flattening and SystemVerilog), of a
design of the printer's corner cases, and of memories of `2 ^ 12` and
`2 ^ 17` entries with sparse contents, whose plain traces, digests of
every entry included, are the same too.

**Files.** Every `tuna` command that takes an example takes a design file
instead, `path.tuna` or any existing file not named like an example, and
`tuna parse <file>` says whether it parses and elaborates. A file's
externs are bound by name to the library's (`Externs.oracle`, *Externs*):
`extern mem = ddr : {…}` is the library's `ddr` if the interface is the
library's on one clock, any one, and the calls of any other extern abort,
which `tuna check` reports. The driver
stays pure: `Driver.main` reads the files that `Driver.exec` will look up
(`Driver.filesToRead`, from the arguments as `exec` splits them) and
passes their contents to `exec` (`Driver.Files`), which reports a file
that does not parse or elaborate as `tuna: path:line:col: message` with
exit code 2. It reads the
file after `--stimulus` the same way (*Simulator (C++)*, stimuli), and
the image files of a design file in a second round: `filesToRead`, given
the files read so far, adds the images that the design file names
(`Surface.Design.imagePaths`), relative to its directory, and `exec`
hands their contents to the elaborator by the path the design writes
(`Elab.Images`); one that is missing or malformed is an error at the
`file` of the declaration, exit code 2 (the `cli-file-errors` test).
`examples/` has `collatz.tuna`, `fifoPipe.tuna`, `fifoPipe2.tuna`,
`memSum.tuna` and `dma.tuna`, the examples of `Tuna.Examples` written by
hand (`fifoPipe2` with both of its FIFOs named modules, the two-element
one instantiating the one-element one at its own type parameter), and
`fifoParam.tuna`, `fifoPipe` again with its FIFO a named module, which the
`cli-files` test checks print and run as those do (`dma` with its
stimulus too, and to the same simulator), and `bram.tuna`, `cpu.tuna`,
`fsm.tuna` (a state machine of one rule per state, whose exclusive rules
the compiler's certificate decouples, *Certificates*) and `decode.tuna`
(a dispatch of sixteen exclusive rules on an opcode after one rule that
conflicts with them all, where the certificate keeps some checks, *Cost*),
designs that are files only, which it checks parse, check, flatten and
print to a text that parses and prints the same.

## Agreement

**One meaning.** The C++ simulation, the RTL output and the core
semantics cannot disagree. A design means what the kernel and the cycle
semantics say, and the circuits, the C++ simulator and the SystemVerilog
are that meaning, not approximations of it: a behaviour on which two of
them would differ is a bug in one of them, never a convention (an extern
"expected to ignore" a signal, a module that "only sees" some), and it is
fixed by one rule that all of them follow, as for the resets of externs
(*Externs*). What enforces it differs by artifact. The proofs tie the
kernel, the cycle semantics, the circuits and the netlist that the
SystemVerilog emitter prints (theorems 1, 3 and 6). The
`sim-*` comparisons tie the C++ simulator to the cycle semantics, trace
for trace, on every example and on stimuli (*Simulator (C++)*). The
SystemVerilog is printed from a netlist proved to compute what the
circuits do, through expression trees proved to mean its nodes and
names proved distinct (theorem 6), by a printer whose text and
scaffolding are unverified, and the library's modules are transcribed by
hand from the specifications; the `rtl-*` comparisons tie both to the cycle semantics,
trace for trace, on the same designs and stimuli as the `sim-*` ones,
by simulating the SystemVerilog with Verilator (*SystemVerilog*), and the
`synth-*` targets check that Yosys synthesizes it. Every command that
runs, compiles, simulates or checks a design takes it optimized, one
switch, `--no-opt`, turning every optimization off at once (*Conventions*):
by default the design flattened and optimized (`Design.optimize`,
*Optimizations*) and its circuits the optimized ones (`Design.compile`,
`Flags.optimized`: the checks between conflict-free rules left out,
*Certificates* under *The compiler*, a port's writes merged one-hot and a
rule's own write flag folded out of its checks), which changes the logic
and not the meaning (`Design.compile_step`, `opt_tick`); with `--no-opt`
the design as written, compiled as Kôika's compiler did
(`Design.compilePlain`, `Flags.plain`). The netlist's hash-consing and
peephole rules and the smart constructors' constant folding and §6.4
multiplexer rules are on either way: they are the baseline, not
optimizations of ours. So the `sim-*` and `rtl-*` comparisons compare
what the backends build by default, and `rtl-fsm-no-opt-trace` and
`rtl-decode-no-opt-trace` the RTL of `--no-opt`; the `rtl-*` comparisons
tie the printer, which has no theorem, and the library's modules to the
semantics.

What ties each pair of artifacts, and what enforces it:

| Invariant | Enforced by |
| --- | --- |
| kernel ↔ cycle semantics: a tick is its fired rules run one at a time | the ORAAT theorems (`oraat`, `oraat_run`, `oraat_value`, `oraat_tree`, and with externs for `Oracle.CallDrivenOn`), for well-formed designs; `#print axioms` guards in `Test/Theorems.lean` |
| a design ↔ its flattening | `flatten_tick`, `flatten_denot` (and `flatten_isFlat`), so every backend can take flat designs only |
| cycle semantics ↔ circuits | the compiler's theorems (`compile_step`, `compile_outputs`, `compile_fired`, theorem 3) |
| cycle semantics ↔ C++ simulator | the `sim-*-trace` and `sim-*-stim` targets: the plain trace of `tuna run --plain` against the program's, line for line (rules fired and failed with why, outputs, every register, every memory's first 256 entries and the FNV-1a digest of all of them, every extern's state), on every example flattened, the designs of `Test/Cpp.lean` and the stimuli; `sim-stim-errors` for the stimulus reader's errors |
| circuits ↔ the emitter's netlist | the netlist's theorems (`netlist_build_step`, `netlist_build_outputs`, `netlist_build_fired`, and with the compiler's `netlist_step`, `netlist_outputs`, `netlist_fired`, theorem 6), for well-formed designs; `Test/Netlist.lean` evaluates both on every example |
| netlist ↔ SystemVerilog (the printer's trees mean the netlist and its names are fresh, theorem 6; its text and scaffolding are unverified, as Kôika's emitter is), and so cycle semantics ↔ RTL | the `rtl-*-trace` and `rtl-*-stim` targets: the trace of `tuna run --plain --rtl` against Verilator's simulation of `tuna verilog --externs`, driven by the generated testbench, byte for byte (rules fired and failed, outputs, every register, every memory's first 256 entries and the digest of all of them), on every design the `sim-*` targets compare and every stimulus; the `synth-*` targets, Yosys synthesizing it for no device and checking the netlist, on all of them but four (*SystemVerilog*); Verilator's `-Wall`, every warning an error but four said spurious in `BUILD`; goldens in `Test/Verilog.lean`, and slang elaboration by hand (0 errors, 0 warnings) |
| library externs: Lean specification ↔ C++ provider ↔ Verilog module | providers: transcription and the `sim-dma-*`, `sim-clockDomains-*`, `sim-bramTest-*` and `sim-bram-trace` comparisons; modules: transcription, the `rtl-dma-*`, `rtl-clockDomains-*`, `rtl-bramTest-*` and `rtl-bram-trace` comparisons, cycle by cycle through the registers and outputs that read them, and the `verilog-externs` test of their ports and every instance's connections; `bram`'s three (`Bram.denot`, `tuna::ext::bram`, `tuna_bram`) compared on `bramTest`, its stimulus (a write that conflicts, a reset that reaches neither memory), `examples/bram.tuna` and the CPU of `examples/cpu.tuna` for 150 cycles, on all three sides |
| a block RAM is a block RAM | `synth-bramTest-ice40` and `synth-cpu-ice40`: Yosys's `synth_ice40` maps `bram` to `SB_RAM40_4K` cells, with few flip-flops |
| the optimized circuits and Kôika's place and route | `timing-fsm` and `timing-decode`: each design's `tuna verilog` and `tuna verilog --no-opt` through `synth_ice40` and `nextpnr-ice40` for an HX8K, one seed, printing the maximum frequency and logic cells of each and asserting nothing of them (*Cost*) |
| image files: one reader | `MemFile.read`, the one definition the elaborator reads `.hex`, `.bin` and `.mif` with, for memories and externs alike, and `MemFile.toHex`, which writes what the SystemVerilog's `$readmemh` reads, read back by the reader in `Test/MemFile.lean`; the C++ and the specification take the image from the IR, which keeps the contents and not the file |
| sizes and widths: what one backend takes, the others take or refuse alike | the table below, from one place in the library for memories (`Mem.maxAddr`, `Mem.unsupported?`); every backend takes values of every width, the C++ simulator's of more than 128 bits compared by `wideOps` and `wideState` |

Supported sizes. Every backend takes values of any width, in state, in
rules and in methods (the C++ simulator's of more than 128 bits are
`wide` ones, *Simulator (C++)*). The semantics takes any memory; the
backends write memories down and so have a limit, and a backend that
cannot take a design says so, never approximates it:

| | semantics (`run`, `fire`) | printer, elaborator | C++ (`cpp`) | SystemVerilog (`verilog`) |
| --- | --- | --- | --- | --- |
| memory entries | any | up to `2 ^ 20` | up to `2 ^ 20` | up to `2 ^ 20` |

A memory of more than `2 ^ 20` entries gets one message wherever it is
refused, `memory m has 2 ^ 24 entries (up to 2 ^ 20 are supported)`
(`Mem.unsupported?`, by the path joined with dots, as a flattening names
it): from `tuna cpp` and `tuna verilog` (exit 2, after `tuna: d cannot be
compiled…:`), `tuna print` and `tuna flatten` (`cannot be printed`),
`tuna run --plain`, whose digest would enumerate it (`cannot be traced`),
the elaborator (at the declaration), and `tuna check`, which lists it as
`unsupported:` and exits with 1 (`Design.unsupported`). `tuna run` and
`tuna fire` take it, since they enumerate nothing. A stimulus value must
fit its method's width, whatever that is, both readers saying so alike.

Known gaps, where agreement rests on reading rather than on a check:

- The RTL trace is the plain trace less what the RTL cannot show, which
  `tuna run --rtl` leaves out (`Cpp.runEvents` with `rtl`, the one
  definition of it, and the testbench prints the rest): the reasons of
  failures, ` (why)` after each rule that failed and `: why` after an
  output or input that failed (`get failed`), since the circuits compute
  whether a rule fires or a method succeeds and not why; and the line of
  every extern instance, its state as its oracle's `format` prints it,
  since its module keeps that state in a form of its own (the library's
  in arrays and lengths, a user's as the user writes it) that the
  harness cannot print. An extern's state is compared only through the
  registers and outputs that read it: a difference that no value method
  shows during the run is not seen (in `dma` and `clockDomains`, `ddr`'s
  responses feed `sum`, and `tick`'s and `random`'s values
  feed registers or the arguments of calls every cycle).
- An extern's module sees the resets that reach the instance by kind and
  clock, `rst` and `arst` per clock, the OR of those of one kind: an
  oracle that tells two resets of one kind on one clock apart by name has
  no module (none here does; `calls`' tells apart two of different
  clocks).
- A design's own externs (not the library's) have whatever C++ and
  Verilog their user supplies, which only the user can keep in step with
  the oracle that `tuna run` uses (the test designs' own, in
  `Test/*Externs.cpp` and `Test/*Externs.sv`, are compared by the `sim-*`
  and `rtl-*` targets); the generated stubs (value 0, every
  call accepted) agree with `Oracle.empty`, not with an example's oracle.
- `Mode.strict` exists only in the semantics: the C++ simulator and the
  circuits are `Mode.fjfj`, so `tuna run --mode strict` has nothing to be
  compared with (its dynamic β is not preserved by flattening, which every
  backend needs; well-formedness checks β statically instead).
- The C++ simulator holds a `wide` value by value, a rule's on the stack,
  and takes its width as a template argument of type `unsigned`: values
  of hundreds of thousands of bits, many to a rule, can exhaust the
  usual 8 MiB stack, and a width of `2 ^ 32` bits or more does not
  compile, where the semantics only takes longer. Nothing checks either;
  hardware comes nowhere near.

## Semantics 1: the kernel (one rule at a time, Fjfj)

The kernel is the reference for *what a design computes*. It is
schedule-free and clock-free: a rule is a transition, and a run is any
interleaving of rules, method calls from the environment, and resets.

A module's **denotation** is its state type and partial functions on it.
A failure (`.error f`) is an abort; `f : Failure` says why, for
diagnostics only: `abort`, `repeatedActionCall inst` (α),
`repeatedValueCall inst meth` (β, strict mode), `valueMethodWrites inst
meth`, `inMethod inst meth why` (a callee failed; nests) and `noSuchRule
name` (an event named no rule).

```
structure Denot (I : Interface) where
  State  : Type
  init   : State
  rules  : List (String × (State → Except Failure State))
  value  : (m : Fin I.values.length)  → State → arg.denote → Except Failure ret.denote
  action : (m : Fin I.actions.length) → State → arg.denote → Except Failure State
  reset  : String → State → State
  tick   : String → State → State     -- an extern's end of cycle; unused by the kernel
  format : State → Std.Format
```

- `Reg.denot`: `State := ty.denote`; `rd0`, `rd1` return the state;
  `wr0`, `wr1` replace it; `reset rs` returns `init` if `rs` is the
  register's reset; no rules; `tick` is the identity (the cycle
  semantics commits registers itself).
- `Mem.denot`: `State := BitVec addr → BitVec data` (`Mem.Contents`),
  `init := m.init`; `rd0 a`, `rd1 a` return `s a`; `wr0 v`, `wr1 v` with
  `v = a ++ d` replace the entry at `a` (`Mem.update s a d = fun a' => if
  a' = a then d else s a'`); no rules; `reset` and `tick` are the
  identity; `format` prints the first `min (2 ^ addr) 8` entries,
  `[v0, v1, ...]`. In the kernel the ports are the same and α allows one
  write of a memory per rule, whatever the addresses.
- `extern`: supplied by an `Oracle`, a structure with
  `denot : String → (I : Interface) → ExternArgs → Denot I`, the meaning
  of an instance by the extern's name, its interface and its arguments. `Oracle.empty` makes every
  extern call fail with `abort`; `Oracle.ofList` takes a table, and
  `Denot.ofFunction` is a stateless combinational function.
  `Externs.oracle` is the library's (*Externs*).
- `node body children`: Fjfj's ⟦(S, R, V, A)⟧.
  - `State := (j : Fin S.length) → (children j).State`.
  - A rule or method body evaluates with the module's initial state `s`,
    a variable environment, the set **α** of instances that already
    received an action call in this invocation, and the set **β** of
    `(instance, value method)` pairs already called.
  - `callValue j m arg`: evaluate `arg` to `v`; `(children j).value m (s j) v`
    must succeed with `r`, else fail with `inMethod`; record `(j, m)` in
    β; return `r`. Reads always see the invocation's initial state.
  - `callAction j m arg`: evaluate `arg` to `v`; if `j ∈ α`, fail (the
    Fjfj restriction); `(children j).action m (s j) v` must succeed with
    `s'`, else fail with `inMethod`; record `j ↦ s'` in α.
  - At the end of a rule or action method, the new state is `s` with
    every `j ∈ α` replaced by its recorded `s'`. All effects are deferred.
  - A value method body must leave α empty; otherwise the call fails
    (well-formedness rejects this statically too).
  - `rules` are the body's own rules plus every child's rules lifted to
    the product state, named `child.rule`.
  - `reset rs`, `tick c` and `format` are pointwise.

The state type of `Module.denot mode O M` is `Module.State O M`, the
state type the cycle semantics shares, by definition for every `M`: the
recursion produces a `Denot.On I (M.State O)`, a `Denot` whose state type
is a parameter.

**Resets.** `Design.reset O D rs` is `Module.reset` with the clocks on
which `D.resets` declares `rs` (`Design.resetClocks`): every register
whose reset is `rs` goes back to `init` (well-formedness puts a register's
reset on its clock), every extern with a method on one of those clocks
takes the oracle's `reset rs`, every other extern is untouched, and
memories have no reset. So **a reset reaches an extern exactly when it is
declared on a clock that one of the extern's methods is on**, here and in
the cycle semantics, whose commit and asynchronous reset follow the same
rule (*Semantics 2*). A module's denotation does not know the design's
reset declarations, so its `reset` presents a reset to every leaf: it is
`Module.reset` when every extern of the tree has a method on one of the
reset's clocks, for instance when the tree has no extern
(`Module.denot_reset`); a design's `reset rs` event is `Design.reset`.

A **design run** is a list of events, `fire rule | action m arg | reset
rs`. `Design.run` stops at the first failure; `Design.trace` reports
every event's outcome and continues, a failed event leaving the state
unchanged.

**Modes.** `Mode.fjfj` is the default. β is recorded but not enforced: a
repeated value call is semantically idempotent, and enforcing it
dynamically would make `flatten` unsound (see below). `Mode.strict`
makes a repeated `(j, m)` abort, exactly as Fjfj's paper semantics. Both
semantics take the mode, and it changes nothing else.

**Relational children** (`Tuna/Semantics/Spec.lean`). A relational specification
`Spec I` is an axiomatic, possibly nondeterministic instance: a state
type, a set of initial states, and relations for its internal steps, its
value methods' results, its action methods' successor states and its
resets; a call with no related result fails. `Spec.ofDenot` is a
`Denot` as one. `Body.evalRel mode specs s a ρ α β o` is `Body.eval`
over specifications, a relation to outcomes `o`: the same equations and
failures, a value call returning any result `(specs j).value m (s j) v`
allows, an action call recording in α any successor `(specs j).action m
(s j) v` allows, and a child without one failing the call with
`inMethod … abort`. `Body.denotRel mode body specs : Spec body.iface` is
`Body.denot` with relations: it starts in any initial states of the
children; a step is a rule run and committed (`runRuleRel`) or one
child's step; `runValueRel` fails with `valueMethodWrites` as
`runValue` does; resets are pointwise. Two calls of one nondeterministic
value method in one invocation (well-formedness rejects them) choose
independently. Over `Spec.ofDenot` children the outcomes of `evalRel`
are exactly `eval`'s, up to why a child failed (`Body.evalRel_ofDenot`).

## Semantics 2: cycles (Kôika)

The cycle semantics says what happens in one clock tick: which rules
fire together, how values forward within the cycle, and what the
registers hold afterwards. It is the semantics RTL and simulators
implement, and the ORAAT theorem (Kôika, Theorem 1) says every cycle is
explained by some sequence of kernel steps.

**Logs.** The hardware log of Kôika §6, per register and exact for two
ports; the paper's list log is equivalent, and this form is also what the
circuit compiler produces, so the compiler proof needs no log alignment.

```
structure RegLog (τ : Ty) where
  rd0 rd1 : Bool
  wr0 wr1 : Option τ.denote
-- L.append ℓ: reads or-ed, a write in ℓ hides one in L
-- L.latest old = wr1 <|> wr0 <|> old

structure MemLog (m : Mem) where
  rd0 rd1 : Bool                                    -- at any address
  wr0 wr1 : Option (BitVec m.addr × BitVec m.data)  -- address and data
-- append as RegLog's
```

A memory's log is a register's with an address on each write: the memory
as a whole is the unit of conflicts, so it is exact for the same reason,
and it is what the circuit needs, one `(en, addr, data)` slot per write
port. A module's log follows its state, `Module.Log : Module I → Type`:
`RegLog` at a register, `MemLog` at a memory, `ExternLog I` at an extern
(`rd`, whether each value method was called, and `wr`, the argument of
each action method called this cycle), one log per child at a node. Unlike the state it does not depend on the oracle.
`empty` and `append` are pointwise, with `append_empty`, `empty_append`
and `append_assoc`. `R` is the beginning-of-cycle state, `L` the log of
the rules committed earlier in the cycle, `ℓ` the current rule's.

**Invokers.** The cycle semantics is compositional like the kernel's,
over the module tree as it is (nothing is flattened). What a call of a
method of `M` does within a cycle is `M`'s *invoker*:

```
structure Invoker (O) (M : Module I) where
  value  : (m) → arg → M.State O → (L ℓ : M.Log) → Except Failure (M.Log × ret)
  action : (m) → arg → M.State O → (L ℓ : M.Log) → Except Failure M.Log
Module.invoker mode O (name : String) : (M : Module I) → Invoker O M
```

`name` is the instance's name in its parent's scope, for diagnostics. A
register's invoker is Kôika's Figure 2, and a memory's Figure 2 with the
memory for the register; an extern's comes from the oracle; a node's
runs the method body with `Body.cycleEval` against its children's
invokers.

**Rule semantics** (`Body.cycleEval`), Kôika Figure 2 with the module
structure. It mirrors the kernel's `Body.eval` case by case, with logs in
place of pending states: `callValue j m arg` evaluates `arg`, checks β in
`Mode.strict`, calls `(inv j).value` against `(R j, L j, ℓ j)`, stores the
returned log at `j`; `callAction` likewise, with the α check. On a
register (`rd0`/`rd1`, `wr0`/`wr1`, in port order):

- `rd0`: abort (`read0AfterWrite r`) if `L.wr0 ∨ L.wr1`; mark `ℓ.rd0`;
  return `R`.
- `rd1`: abort (`read1AfterWrite1 r`) if `L.wr1`; mark `ℓ.rd1`; return
  `L.wr0` if present, else `R`. The paper's Read1 also forwards the
  rule's own port-0 write (`L ⊎ ℓ`); that intra-rule forwarding is
  deliberately not implemented, so that a rule's reads see the
  rule-initial state, as in the kernel.
- `wr0 v`, with `M := L ⊎ ℓ` (`ℓ` after evaluating the argument): abort
  (`write0Conflict r`) if `M.wr0 ∨ M.wr1 ∨ M.rd1`; set `ℓ.wr0 := v`.
- `wr1 v`: abort (`write1Conflict r`) if `M.wr1`; set `ℓ.wr1 := v`.
- A second action call on the same instance within the invocation aborts
  first (α, `repeatedActionCall`), so `wr0; wr1` on one register aborts.

On a memory, Kôika's rules with the memory as the conflict unit: state
and forwarding are per address, conflicts per memory, and a cycle writes
it once per port. With `R` the beginning-of-cycle contents:

- `rd0 a`: abort (`read0AfterWrite m`) if `L.wr0 ∨ L.wr1`, at any
  address; mark `ℓ.rd0`; return `R a`.
- `rd1 a`: abort (`read1AfterWrite1 m`) if `L.wr1`; mark `ℓ.rd1`; return
  `d` if `L.wr0 = some (a, d)`, else `R a` (`MemLog.forward`). Only an
  earlier rule's port-0 write is forwarded, as for a register, so the
  circuit needs at most one address comparator per port-1 read.
- `wr0 (a ++ d)`, with `M := L ⊎ ℓ`: abort (`write0Conflict m`) if
  `M.wr0 ∨ M.wr1 ∨ M.rd1`, at any address; set `ℓ.wr0 := (a, d)`.
- `wr1 (a ++ d)`: abort (`write1Conflict m`) if `M.wr1`; set
  `ℓ.wr1 := (a, d)`.

So two rules writing different addresses through one port conflict in a
cycle (the `memConflict` example), though they would not as registers;
this is the price of compiling to one write port.

On an extern, Kôika's rules with the extern's methods as its ports, in
the order of its interface: every value method before every action
method (as `rd0` before the writes), and the action methods in the order
they are declared (as `wr0` before `wr1`). With `R` the
beginning-of-cycle state:

- a value call `m`: abort (`externValueAfterAction e m`) if `L` has an
  action call, of any method (as Read0, `L` only: a rule's value calls
  see the state the rule started in, in the kernel too, so one after an
  action call of the same rule agrees already); mark `ℓ.rd m`; return the
  oracle's value method on `R`;
- an action call `m v`, with `M := L ⊎ ℓ`: abort if `M` has a call of `m`
  (`externActionTwice e m`) or of a method `k` declared after `m`
  (`externActionOrder e m k`); the oracle's action method must accept `v`
  on `R`, as in the kernel; set `ℓ.wr m := v`.

The commit applies a cycle's action calls in method order and the kernel
in the order they are made, so an out-of-order call aborts, as `wr0`
after `wr1` does on a register. `ℓ.rd` is recorded only for the
circuit's `wf`, as `rd0` is: no rule checks it.

On a node child: run the child's method body against the child's
`(R j, L j, ℓ j)` with fresh α and β; a value method's body may not make
an action call (`valueMethodWrites`). A register's or a memory's
failures name it, and so do an extern's port conflicts; the failures of
an extern's oracle or of a node are wrapped in `inMethod inst meth`, so
diagnostics match the kernel's. `abort`, `let_`, `seq`, `ite`,
operators: as in Kôika.

**Schedules.** `Module.runSchedule` runs a module's `schedule c` from a
log `L` (empty at the top) and returns the extended log, the
environment's results (`TickOut`) and the rules that fired and failed
(`Fired`, named with the instance path, `q.rule`). A `rule i` item runs
the rule with `ℓ := ∅`; on success `L := L ⊎ ℓ`, on abort `L` is
unchanged (Kôika's SeqLog/SeqFail). An `inst j` item runs child `j`'s
`schedule c` against `(R j, L j)` and puts the returned log at `j`.
`value m` and `action m` items are the environment's calls on the top
module: a `TickEnv` gives an argument for every value method and an
optional argument for every action method; each call runs like a rule
(a successful call's log is appended to `L`, so its reads constrain later
writes), and its result, or its failure unwrapped, is returned with the
tick.

**Commit** (`Module.commit O c rdecls resets`, with the design's reset
declarations `rdecls` and the resets asserted in the tick). After the
schedule, for every register on clock `c`: if its reset is asserted in
this tick, `init`; otherwise `wr1`, else `wr0`, else the old value.
Registers on other clocks are unchanged; a register samples its own
reset only. A memory on `c` applies `wr0`, then `wr1` (`MemLog.apply`):
both take effect at different addresses, and `wr1` wins at the same one;
a memory samples no reset, and one on another clock is unchanged
(`commitMem_empty`: an empty log changes nothing). An extern
(`Module.commitExtern`) applies its recorded action calls in method
order, the order the conflict rules made them in, each to the state the
previous one left (skipping a call that fails there), then the oracle's
`tick c`, at every tick of every clock: the oracle decides what a clock
means to it. Then, if one of its methods is on `c`, it samples the
resets: the oracle's `reset rs` for every reset `rs` that `rdecls`
declares on `c` and that is asserted in the tick, in declaration order
(`Module.sampledResets`), so that a reset wins over the cycle's calls, as
a register's reset wins over its writes; an extern with no method on `c`
samples none (`Module.externResets`, which is the same as presenting an
extern the asserted resets of `c` among those declared on its methods'
clocks, `externResets_eq`). This is the kernel's rule (*Semantics 1*,
resets): a reset reaches an extern exactly when it is declared on a clock
that one of the extern's methods is on, a synchronous one at the commit
of a tick of its clock in which it is asserted, an asynchronous one there
too and also at once, as an event (below). What a reset that reaches an
extern does to it is the oracle's business.

`Design.tick mode O D c env s (resets := none asserted)` is the schedule
from an empty log, then the commit with `D.resets`; it returns the new
state and a `TickResult` (the cycle's log, `TickOut`, `Fired`).
`Design.formatLog` prints a log one line per register, memory or extern
touched (`q.valid: rd0, wr0 := 0x0#1`, `rf: rd1, wr0[0x0#2] := 0x2a#8`,
`acc: peek, add(0x01#8)`), the simulator's view of a cycle.

**Resets.** A `ResetDecl` is synchronous or asynchronous. Both are
sampled at a tick of the reset's clock, by the registers with that reset
and by the externs with a method on that clock (see the commit). An
asynchronous reset is also an event of its own, `Design.asyncReset rs`,
which is `Design.reset rs` without a tick: every register with that reset
goes to `init`, and every extern with a method on the reset's clock takes
the oracle's `reset rs`; for a synchronous reset it does nothing.

**Clocks.** A rule has a clock. Well-formedness requires an action
method call to be on the rule's clock. A value method call across clocks
is allowed and total (it reads the current committed state), because
that is how a synchronizer is written; a lint reports every such
crossing.

**Multiple clocks** interleave arbitrarily: a design run is a list of
events `tick c env resets | asyncReset rs`. `Design.runCycles` returns
the final state and, for every event, a `CycleStep`: the tick's result
(`none` for an asynchronous reset) and the state after the event.
`Design.cycles n` is `n` ticks of one clock with no inputs or resets. A
stimulus file writes a run down in design terms (*Simulator (C++)*);
`Stimulus.run` runs one for the traces, numbering each tick among the
ticks of its clock.

**Forcing.** A state and a log are functions over the module tree, and a
commit or an append is a function that calls the one before it, so a run
that only applied them would walk every earlier tick, or every earlier
rule, at each read. The compiled code does not: `Module.force` tabulates
a state (`FinTable` at a node, `MemTable` for a memory of up to
`Module.tickMems` address bits) and `Module.Log.force` a log, both proved
to be the identity, and `Design.tickForced` forces the state after the
commit while `Module.runScheduleForced` forces the log after every
schedule item. The `@[csimp]` theorems `tick_eq_forced` and
`runSchedule_eq_forced` make those what runs, so a run of ticks is linear
in its length and what runs is still the semantics the proofs are about.
`Design.runCycles` and `Design.cycles` come after those theorems in their
module (`Tuna.Semantics.Force`, which the code modules after the
semantics import rather than `Tuna.Semantics.Cycle`) so that their compiled code
takes the forced tick. `Stimulus.run`
forces the state after every event as well, with memories up to the
`mems` its caller gives: `Cpp.runEvents` gives `Mem.maxAddr`, so the
plain trace lists and digests each memory from one table.

## Well-formedness

Typing is intrinsic. `Design.WF` adds the following. `Design.problems`
lists every violation as a `Problem` naming the path of its module and
what is involved, in pre-order of the tree, so the same function is the
decision procedure (`WF` is `problems = []`, decidable; `wf` is the
`Bool`) and the diagnostic. Schedules are functions, so only the
schedules of declared clocks are inspected.

- the design declares each clock once and each reset name once
  (`clockDeclaredTwice`, `resetDeclaredTwice`, one problem per name), so
  that a reset name means one reset, of one kind, on one clock: two
  declarations of `rst`, on two clocks or as two kinds, would leave open
  which ticks sample it and which externs it reaches;
- every clock named by a register, a memory, a rule, or a method
  signature of a node's own interface or of an extern is declared; a
  register's reset is declared and on the register's clock;
- a rule's action calls are on the rule's clock; an action method body's
  action calls are on the method's clock;
- a value method body makes no action calls;
- in `schedule c`, for each declared clock `c`: every rule exactly once
  if `c` is its clock and never otherwise; `inst j` exactly once if `j`
  has a rule on `c` (its own or a descendant's) and at most once
  otherwise; a `value m` or `action m` item at most once, and only if `c`
  is the method's clock;
- the **static β check**: along any control-flow path a rule or method
  body calls a given `(instance, value method)` at most once, unless the
  method's argument type is `unit`. `Action.valueCallCounts` computes the
  most calls on one path: sequencing adds counts, `ite` adds the
  condition's to the larger of the branches'. A memory's read takes an
  address, so a rule reads one address per port: reading two entries
  through port 1 takes two rules, as in the `memFwd` example.

Lints (`Design.lints`, never required): value calls across clock domains;
rules that make no action call; registers that nothing in their parent
writes, or reads (a register's value is observable only through a read,
so a design's result register with no method reading it is reported);
the same for memories (`memoryNeverWritten`, `memoryNeverRead`: lints of
their own rather than a register lint with a kind, so each says what it
is about; a ROM is a memory never written); `value`/`action` items in the
schedule of a module other than the top, which the semantics ignores;
externs without methods.

## Flattening

`Module.flatten : Module I → Module I` (`Tuna/Flat/Flatten.lean`) does once,
syntactically, what both semantics do when a node calls a sub-module's
method: run the method's body in the sub-module's place. A register, a
memory or an extern is already flat. A node becomes one node with the same
interface whose children are leaves:

- **Instances.** The children's leaves, in scope order: a register, memory
  or extern child is itself; a node child is replaced by its own leaves,
  named with its name as a prefix (`q.valid`, `q.p.c`), then its **token**
  `q.tok`, a node without children whose interface has, for each of the
  child's action methods, an action method of the same name and clock
  taking `unit`, whose body is `skip`.
- **Code.** `Action.inline` translates every call of a child (`CallTr`,
  `Module.callTr`): a call of a leaf child is the same call of the leaf at
  its new place; a value call of a node child is `let arg = <arg> in
  <body>` with the child's value method body, itself inlined, and made
  read-only (`Action.readOnly`: action calls become `abort`, since a value
  method that makes one fails in both semantics); an action call of a node
  child is `let arg = <arg> in q.tok.m(); <body>`. `Action.weakenTail`
  moves a method body, whose only variable is `arg`, under the caller's
  variables.
- **Rules.** The node's own, then each node child's, recursively, in order,
  named with their path (`q.rule`, `q.p.rule`): `Design.ruleNames` is
  unchanged.
- **Schedules.** The node's, with `rule i` kept, every `inst j` replaced by
  the items standing for child `j`'s schedule (its rules at their new
  positions, its own `inst` items replaced in turn), and the environment's
  `value` and `action` items kept at the top and dropped below it, where
  the semantics ignores them. An `inst` item of a leaf is dropped: a leaf
  has no schedule.

The token keeps Fjfj's α, one action call per instance per invocation:
both semantics check it by instance, and a second action call on a former
child is a second call on its token. It is a node rather than a 0-bit
register because a register's writes conflict across the rules of a cycle
(Kôika's Write0 and Write1), and two rules of one cycle may each call an
action of the same instance (`fifoPipe`'s `consume` and `produce`).

`Module.IsFlat` (decidable) says that a node's children have no children;
`Module.flatten_isFlat` proves it of every flattening. `Module.flatState`
and `Module.flatLog` give the flattening's state and log for the tree's,
leaf by leaf (a token has neither), `unflatState` and `unflatLog` read
them back (`unflatState_flatState`, so `flatState` is injective), and
`Design.flatState` and `Design.flatLog` are the same for designs. `tuna
flatten <example>` prints a flattened example.

## Circuits and compilation

The RTL backend is Kôika's §6 for a *flat* module, with the cycle
semantics in `Mode.fjfj` as its specification: `Tuna.Flat.Basic`,
`Tuna.Circuit.Basic`, `Tuna.Circuit.Compile`, and the printer
`Tuna.Backend.Verilog`.

### Flat modules

```
inductive Leaf : Interface → Type
  | reg (r : Reg) : Leaf r.iface | mem (m : Mem) : Leaf m.iface
  | extern (name : String) (I : Interface) : Leaf I
  | childless (body : Body []) (h : body.rules = []) : Leaf body.iface
inductive FlatModule : Interface → Type
  | mk (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2) : FlatModule body.iface
FlatModule.toModule : FlatModule I → Module I          -- node body (leaves ·).toModule
Module.toFlat? : Module I → Option (FlatModule I)       -- toFlat?_toModule
Design.toFlat? : (D : Design) → Option (FlatModule D.iface)
```

`FlatModule` is indexed like `Module.node`, so `toModule` needs no cast
and its state is one leaf state per position by definition. Its `State`,
`Log` and `tick` are those of `toModule`. Every example but `fifoPipe`,
`fifoPipe2` and `fjfjViolation` is flat, and **every design whose top
module is a node compiles after flattening** (`Design.flatten_compile`;
a register, a memory or an extern at the top is its own flattening and
has no schedule to compile): `Module.flatten`'s children are registers, memories,
externs and tokens, and a token is a childless node (`Leaf.childless`, a
node over the empty scope without rules, so its schedule does nothing
below the top). A childless node has no state and its log records
nothing; its methods can only compute from `arg` and abort. A value call
of one compiles to its method's body (`compileClosed`, `compileAction`
without instances), whose `ok` the caller's `ok` takes; an action call
to the α check and the body's `ok` (a token's body is `skip`, so it is the
α check alone). Its next state is nothing, and the emitter prints
nothing for it. `tuna <command> --flatten` flattens the example first,
so `tuna verilog --flatten fifoPipe` prints a design with a sub-module.

### Circuits

A circuit is Kôika's minimal RTL with Tuna's operators as gates, typed
like actions, over the leaves of a scope `S`, the inputs of the top
interface `I`, and the log wires that the previous item of a schedule
left:

```
inductive Circuit (S : Scope) (I : Interface) : Ty → Type
  | const v | unop op a | binop op a b | mux c t e
  | leafValue j m arg   -- value method m of leaf j on the beginning-of-cycle state
  | leafReady j m arg   -- whether action method m of leaf j accepts arg (1 for registers, memories)
  | inputArg m | inputEn m | inputActArg m   -- the TickEnv's value arguments and action calls
  | inputReset rs                            -- whether reset rs is asserted
  | prevRd j m | prevWr j m | prevData j m   -- leaf j's rd, wr and data wires in the previous log
structure LeafVals (J : Interface) where     -- the values of one leaf's log wires, as tables
  rd : Table (fun _ => Bool) J.values
  wr : Table (fun _ => Bool) J.actions
  data : Table (fun sig => sig.arg.denote) J.actions
abbrev LogVals (S : Scope) := Table (fun b => LeafVals b.2) S
Circuit.eval O leaves R env resets vals : Circuit S I τ → τ.denote
```

`eval` is structural; an extern whose oracle fails reads as `0` (the
compiler's correctness assumes total externs). The `prev*` wires read
`vals`, the values of the log after the previous item (`LogVals.empty`,
all `0`, before the first), as data: the compiler names the log after
each item rather than copying its circuits into the next item's (*The
compiler*), and the next item's circuits are evaluated in its values.
The compiler builds its glue with smart constructors (`notS`, `andS`,
`orS`, `impliesS`, `allS`, `muxS`, and `muxB` for Booleans): the constant
folding and multiplexer rules of Kôika §6.4 (`c ∧ 0 → 0`, `Mux(c, x, x)
→ x`, `Mux(c, Mux(c', x, y), y) → Mux(c ∧ c', x, y)`, …), plus `c ∧ c →
c`, `c ∨ c → c` and `Mux(c, a ∨ b, a) → a ∨ (c ∧ b)`; for the scheduler's
data wires, `orBits` (`0 ∨ x → x` at any width) and `gateS g d`,
`Mux(g, d, 0)` simplified. These are on whatever the compiler's flags
say. One fold more is an optimization, taken only where asked
(`Flags.foldFire`): `andFoldS`, `andS` with `a ∧ (¬a ∨ b) → a ∧ b`, at
an item's `ok ∧ wf` (`andWith`): a guarded rule's `fire` is its guard
and its checks, and a check is an implication from a flag of its log,
which is often the guard's wire. Each comes with
`eval (fooS …) = eval (foo …)`, so a proof rewrites them away first.
Equality of circuits is decidable (`beq`, proved sound), comparing
pointers first.

### The compiler (Figures 3–5)

The hardware log of a leaf with interface `J` (`LeafLog`) is, per value
method, whether it was called (`rd`: a register's `rd0`, `rd1`, an
extern's value methods) and per action method whether it was called and
with what (`wr`, `data`: `wr0`, `data0`, …; a memory's data is its
argument, address above data; an extern's is its enable and argument). It is `RegLog`, `MemLog` or
`ExternLog` as circuits, `wr` and `data` being the `Option`. `HwLog S I`
is one per leaf. Logs and α are `Table`s, data read as functions
(`L j`, `ℓ.rd m`), so that each wire is built once and shared.

`compileAction leaves L a ρ ℓ α ok` returns `(ret, ℓ, α, ok)`, shaped
like `Body.cycleEval`. Adaptations of Figure 3, all from the semantics:

- A rule starts from the empty log, not Figure 4's (whose `data0` starts
  as `L.data0`): a port-1 read forwards only what earlier rules wrote
  through port 0, never the rule's own write. A register's `rd1` is
  `Mux(L.wr0, L.data0, R[r])`, a memory's `Mux(L.wr0 ∧ L.addr0 = a,
  L.data0, R[a])`.
- `callAction j` requires `¬α j` and sets it (Fjfj's α); then the leaf's
  own condition: Write0's `¬(ℓ.wr0 ∨ ℓ.wr1 ∨ ℓ.rd1)`, Write1's `¬ℓ.wr1`,
  for an extern `¬ℓ.en k` for every `k ≥ m`, and `leafReady j m arg`
  (the first conjunct is implied by α, and kept so that each call
  compiles as its invoker reads), and for a childless node its body's
  `ok`. A value call has a condition too, `1` but for a childless node's
  body; an extern's marks `ℓ.rd m`, as a register's `rd0` does.
- The checks against `L` are deferred to `wf` (Figure 5) per register
  and memory; for an extern, `ℓ.rd m ⟹ ¬L.en k` for every value method
  `m` and action method `k`, and `ℓ.en m ⟹ ¬L.en k` for every action
  method `m` and `k ≥ m`. Since `L` is fixed during a rule and `ℓ`'s
  flags only rise on the paths that make the calls, checking at the end
  is checking at the call.
- `ite` compiles both branches from what the condition left and
  multiplexes every wire (value, log, α, `ok`) on the condition.

The scheduler folds the schedule over `L` from the empty log: a rule
fires when `ok ∧ wf L ℓ` (less the checks a certificate leaves out,
*Certificates* below), and `L := Mux(fire, L ++ ℓ, L)` (`HwLog.mergeWith`).
Kôika's compiler builds that as written, one multiplexer per wire, a
data wire `Mux(fire, Mux(ℓ.wr, ℓ.data, L.data), L.data)`, a chain over
the items that write a port (`Flags.plain`). By default (`Flags.onehot`)
it is an AND-OR (`HwLog.mergeGated`): a flag is `L ∨ (fire ∧ ℓ)`, and a data
wire `L.data ∨ Mux(fire ∧ ℓ.wr, ℓ.data, 0)`, so that a port written by
several items gets the OR of their gated writes, which synthesis
balances into a tree, rather than a chain of multiplexers, each over the
data before it, which it cannot. The OR is the write because at most one
write of a port survives a cycle (a second fails Write0 or Write1, and an
item merges only when `ℓ` may follow `L`, which then writes nothing where
`ℓ` writes) and because a data wire is `0` wherever its flag is `0` (in
the empty log, and kept by both merges: `HwLog.DataZero` in the proof). It
is Bluespec's exclusivity-aware multiplexer without the static condition:
the semantics makes the writes exclusive, so nothing needs to know
which. A port that one item writes compiles as with a multiplexer, and
one that no item writes stays a constant. A `value m` item
compiles the method body with `inputArg m`; its result is `ret`, its
`ok` is `ok ∧ wf ∧ ¬α` (a value method that made an action call fails,
`valueMethodWrites`), and on success its log merges like a rule's. An
`action m` item compiles the body with `inputActArg m`; its `ok` (`ok ∧
wf`) says whether a call would succeed, and the log merges when
`inputEn m ∧ ok`. `inst` items are a leaf's empty schedule.

Every other item is a *stage* (`Stage`): the log after it, wire by wire,
and what it gives (`StageOut`: a rule's `fire` wire with its name, a value
method's `ret` and `ok`, an action method's `ok`), compiled over the log
before it as the item reads it, `L.named`: each wire by its name
(`prevRd j m`, …), but a constant as itself, so that the smart
constructors still fold what is known statically (a register that no
earlier rule wrote, a rule that always fires). The first item reads the
empty log, all constants. A clock's circuits (`ClockCircuits`) are its
stages in schedule order, the list built last first and reversed once,
and the leaves' next states, which read the log after the last stage by
name too. Evaluating them (`ClockCircuits.run`) evaluates each stage's
log wires once, in the values of the log before it, to the values after
it (`HwLog.vals`), and records the stage's output there.

At the end, a register on the tick's clock takes `Mux(reset, init,
Mux(L.wr1, L.data1, Mux(L.wr0, L.data0, R[r])))`, one on another clock
`R[r]`; a memory on the clock gets two write ports `(en, addr, data)`; an
extern gets `(en, arg)` per action method and, if one of its methods is
on the clock, for each reset the design declares on the clock, its name
and `inputReset` (`ExternNext`, none for an extern of another clock
domain), so the compiler takes the design's reset declarations
(`FlatModule.compile f rdecls`, `D.resets` in `Design.compileWith`).

```
structure Compiled (D : Design) where
  flat : FlatModule D.iface
  flat_eq : flat.toModule = D.top
  clock : String → ClockCircuits ...  -- stages (log, output), next per leaf
structure Flags where
  cert : Certificate      -- which checks are left out
  onehot : Bool           -- merge a port's writes as an and-or rather than a priority mux
  foldFire : Bool         -- fold an item's own write flag out of its checks (`andFoldS`)
Flags.optimized := ⟨.static, true, true⟩
Flags.plain := ⟨.dynamic, false, false⟩   -- Kôika's compiler as it was
Design.compileWith : Flags → (D : Design) → Option (Compiled D)
Design.compile D := D.compileWith .optimized   -- every optimization
Design.compilePlain D := D.compileWith .plain  -- none
Compiled.step C O c env resets R : D.State O    -- evaluate the stages, then every leaf's next state
Compiled.outputs C O c env resets R : TickObs D.iface
```

`step` evaluates the stages in order on `R`, then the next-state
circuits in the values of the last stage's log: a register takes its
circuit's value, a memory applies port 0 then port 1 (`MemLog.apply`),
an extern applies its enabled calls in method order (`ExternLog.apply`),
then `tick c`, then the `reset` of each of its resets whose circuit is
`1`, in order, as `Module.commitExtern` (`Leaf.extern_resets`).
`outputs` is what the environment sees, a `TickOut` without the reasons
of failures (`TickOut.observe`).
`Test/Compile.lean` checks `C.step … R` against `(D.tick .fjfj …).1`,
`outputs` against `observe`, and the rules that fire against `Fired`, at
every tick of runs of every flat example (the runs of `Test/Cycle.lean`,
with their inputs, two clocks and both kinds of reset), of designs with
an extern's action method, an extern sampling resets, externs on two
clocks with resets of both kinds on each (`resetDomains`), an extern's
ports in and out of order, every memory port conflict, methods in the
top schedule, a value method that writes, and a chain of 20 conflicting
rules, and of every example flattened and a design two levels deep,
flattened, all of it compiled as Kôika's compiler did (`Flags.plain`);
then all of it again with every optimization (`Flags.optimized`), and a
state machine, whose certified `fire` wires read no earlier log and are
smaller (*Certificates*), under the certificate alone or with the rest.

**Certificates.** Kôika's compiler checks each rule's log against the log
of the rules before it, leaf by leaf (`wf`), so a rule's `fire` wire
depends on the `fire` wires of every earlier rule that touches its leaves:
in a state machine of one rule per state, the last rule fires when its
guard holds and none of the others fired, though the guards already say
that at most one holds. Bluespec's scheduler knows statically that
conflict-free rules need no logic between them. The compiler takes a
*certificate* (`Certificate`), which says, of a body, the items before a
rule in a schedule, the rule and a leaf, that the rule's check at that leaf
may be left out: the rule then fires when `ok ∧ wfWith skip L ℓ`, `wf`
with a constant `1` at the leaves `skip` names (`HwLog.wfWith`,
`Certificate.skip`; the environment's `value` and `action` items keep
every check). `Certificate.dynamic` names no leaf. `Certificate.static`
is the static conflict analysis of *Optimizations*, `Body.skipCheck pre r
k`: every item of `pre` that may call leaf `k` (`Body.itemInstances`) is
a rule conflict-free with `r` (`Rule.ConflictFree`, `Body.certifies`), or
one of the environment's `value` and `action` items whose method body is
independent of `r`'s (`Action.Independent`, as `Rule.Independent` is of
two rules' bodies), so that whenever `r`'s condition holds the earlier items have written
nothing at `k` that `r`'s calls would conflict with. A pair that is
conflict-free by its guards alone (`Rule.ExclusiveGuards`) has a side
condition: no item from the earlier rule up to `r` writes through port 0
an instance that both guards read through port 1
(`Rule.sharedForwardReads`, `Action.readsPort1`, `Action.writesPort0`),
since `rd1` forwards port-0 writes, and `r`'s guard could otherwise see a
value the earlier rule's did not, and both hold. The certificate is per
position and leaf, and the check it leaves out is against the whole log
before the rule, so one item before `r` that is not certified keeps the
check at the leaves it calls. Independent pairs gain nothing in the
circuits: the smart constructors already fold the checks against wires
that no earlier rule can set (Kôika §6.4, the `L.wr` wires constant `0`).
Exclusive guards are what the certificate decouples: in
`examples/fsm.tuna`, the `fire` wires of `s1` and `s2` are their guards
alone, where with every check they read the log `s0` left, and `stall`,
unguarded and writing what they write, keeps its checks, the only thing
that says it fires when none of them did (`Test/Compile.lean`). What
that buys in hardware, on `fsm` and on `examples/decode.tuna`, is in
*Cost*, with two restructurings measured there: checks per item rather
than against the whole log, deferred, and a one-hot merge of the log's
data, taken up as `LeafLog.mergeGated` (`Flags.onehot`). What a certificate must say
of the cycle semantics is `Certificate.Sound` (`Tuna.Proofs.Certificate`):
after the items before it, a rule whose condition holds as the circuits
compute it finds nothing written at the leaves the certificate names.
`Certificate.dynamic_sound` is immediate; `Certificate.static_sound`
(`Tuna.Proofs.Certify`) is the proof of the static one, and the compiler
is correct under any flags whose certificate is sound, whichever merge
and fold they ask for (`Design.compileWith_step`, *Theorems*), so
`Design.compile`, under `Flags.optimized`, is (`Design.compile_step`),
and `Design.compilePlain`, Kôika's compiler as it was (`Flags.plain`:
every check kept, a port's writes merged by priority, nothing folded),
as well. The certificate, the merge and the fold are one switch with the
design's optimizations: the SystemVerilog backend compiles under
`Flags.optimized` by default (`Design.toVerilog`, `Design.emitVerilog`
and `Testbench.program` take the flags), so that the `rtl-*` targets
compare the optimized circuits with the cycle semantics, trace for
trace; `tuna verilog --no-opt` and `tuna testbench --no-opt` compile the
design as written under `Flags.plain`.

### SystemVerilog

`Design.toVerilog` (and `tuna verilog <example>`) prints one module per
design: a port per clock and reset, `<m>_arg`, `<m>_ret`, `<m>_ok` per
value method, `<m>_en`, `<m>_arg`, `<m>_ok` per action method (ports of
width 0 left out); registers as `logic` with their initial value and an
`always_ff` per clock and reset (an asynchronous reset in the
sensitivity list); a memory as an unpacked array initialized in its
declaration or an `initial` block, read combinationally, written by its
two ports in an `always` (port 1 last, so it wins; not an `always_ff`,
below); an extern as an instance of a
module of its name, with `<m>_arg`/`<m>_ret` per value call (numbered
when one method is called with several arguments), `<m>_rdy_arg`/
`<m>_rdy` per readiness query, `<m>_en`/`<m>_arg` per action method,
and per clock of its methods `clk`, the design's port of the clock, `rst`,
the OR of the design's synchronous resets declared on that clock, and
`arst`, the OR of its asynchronous ones (`1'b0` if none), numbered
`clk_0`, `rst_0`, `arst_0`, `clk_1`, … by the clock's position among
the instance's clocks when it has several: the resets that reach it in
the semantics, and no other (an extern does not see the ticks of other
clocks either, which the semantics presents to it and the library's
specifications ignore). The ports are named by what they carry, never
after the design's clocks and resets, so that two instances of one
extern on two clocks are instances of one module: until the RTL was
simulated, `resetDomains` instantiated `accum` once with ports `clkA`,
`rstA`, `arstA` and once with `clkB`, `rstB`, `arstB`, which no one
module can have. A reset is presented by its kind, not its name: an
oracle that tells apart two resets of one kind on one clock has no
module. An instance of a library extern is an instance of the library's
module, every port of it connected (*Externs*); a childless node (a
token) is nothing at all. The emitter knows an
instance's port by what it carries (`Verilog.ExtPort`), which names it,
for the library's modules (`libraryPorts`) and the instances alike, so
that a value method `x_rdy` has `x_rdy_ret` and is not taken for the
readiness of an action method `x`.
A memory's initial contents (`Mem.image`) are every entry, in the
assignment pattern of its declaration, eight items a line, `'{8'ha0,
8'ha1, 8'ha2, 8'ha3}`; or, when that writes more, an `initial` block that
fills the memory with the most common value and writes the entries that
differ, four a line: `initial for (int a = 0; a < 512; a++) m[a] =
8'h5a;` when every entry holds one value, else `initial begin`, the loop,
`m[37] = 16'h6dcf; …`, `end`, the loop's variable fresh. Until Yosys read
the output, the default and the exceptions were a pattern too, `'{default:
16'hbeef, 37: 16'h6dcf, …}`, which Verilator and slang read and Yosys's
front end does not. A memory's write ports are therefore in an `always
@(posedge clk)`, not an `always_ff`: a variable that an `always_ff` writes
may not be written by another process (IEEE 1800 §9.2.2.4, which slang
enforces), as the `initial` block would. A register's initial value is its
declaration's initializer, which is not a process, and its updates stay
in an `always_ff`. The most common value as the default rather than 0
writes the fewest items, and every value is a constant, so the contents
are the same whichever form is printed.
`Design.toVerilog` returns the text or why there is none: a top module
that is not flat, a memory of more than `2 ^ 20` entries (the C++
simulator's message, *Agreement*), a method of a library instance
called with several arguments, or an extern instance that would have two
ports of one name (`x_rdy_arg` for both a value method `x_rdy` that takes
an argument and the readiness of an action method `x`); `tuna verilog`
prints the reason with exit code 2. With `--externs` (`withModules`) the library's modules that
the design instantiates follow its module, so that the output elaborates
by itself. The circuits are compiled with every optimization by default
(`Flags.optimized`, *Certificates*), and as Kôika's compiler did with
`--no-opt` (`Flags.plain`), the design then as written; the netlist's
hash-consing and peephole rules below are on either way, the baseline
rather than one of the optimizations.
The emitter has two phases. The first, `Verilog.Netlist.build`
(`Tuna/Backend/Netlist.lean`), makes the typed circuits of every clock
one hash-consed netlist with its roots and no names (`Verilog.Built`:
what each leaf takes, a register's reset already peeled off its next
value, the outputs, each rule's `fire`), and has a semantics,
`Node.value` (`Tuna.Proofs.Netlist`): the conversion is proved in
`Tuna.Proofs.NetlistBuild` (`build_step`, `build_outputs`,
`build_fired`), the peepholes in `Tuna.Proofs.NetlistRules`
(`mkNode_sound`), and the conditions of the conversion of a well-formed
design in `Tuna.Proofs.NetlistWF` (`Design.netlist_step_wf`, theorem 6).
The second, `Verilog.emitBuilt`, prints
the text from the roots and the design, never reading a circuit: it
chooses the wires and builds the trees (`Verilog.plan`, a `Verilog.Plan`:
each wire's definition, `Expr.define`, and each root, `Expr.ofNode`, an
`Expr` of `Tuna/Backend/Expr.lean` that unfolds its node down to the
wires, the results of extern calls and the atoms), proved to mean their
nodes in `Tuna.Proofs.NetlistExpr`; then it names the ports, leaves and
wires, formats the trees (`Expr.print`) and scaffolds the registers,
memories, instances and ports around them. The circuits are
converted stage by stage as the roots (next states, outputs) reach them:
a `prev*` wire is the node of the previous stage's wire, so each named
log wire is one node. Peepholes: constant folding by the IR's own
operators, Boolean identities, Boolean multiplexers as gates, Kôika's
§6.4 rules for a multiplexer in a branch of another (which the compiler
cannot apply across stages, reading the previous log by name; with them
every example prints as it did when the compiler's circuits were trees),
the halves of a memory write's concatenation, absorption (`(a | b) & b`
is `b`, which a rule's `fire` would otherwise keep from its `wf`), a shift
by a constant of the operand's width or more (0, or copies of the sign
bit, which slang otherwise warns of). A part-select of all of a value's
bits is the value, so that a 1-bit wire, a scalar, is never indexed:
`{{63{n[0]}}, n}`, the sign extension of 1 bit, was an error of slang's
and of Verilator's, which the shift's folding first printed. Nodes
used once are printed inline, others (and roots, operands of a
part-select, arithmetic shifts) as wires, and each rule's `fire` is
a wire of its own, `<rule>_fired` (`1'b1` for a rule that always fires),
which nothing in the module reads: it says which rules a cycle fires, to
a reader and to the testbench. The goldens of `Test/Verilog.lean` and
`Test/Chain.lean` were printed again once for these wires, the ports of
other externs' clocks and resets, and absorption. Names are sanitized: a character other
than a letter, a digit or `_` becomes `_`, a leading digit gets a `_`
before it, and a reserved word, any of the 248 of IEEE 1800-2017's
Annex B (`Verilog.keywords`, Verilog's and SystemVerilog's), a `_` after
it (`input` becomes `input_`, `new` `new_`). What is not verified, as
Kôika's printer is not, is the formatting, `Expr.print` (an expression's
text, and SystemVerilog's reading of it: its operators, widths and
parentheses), and the scaffolding; the trees it formats are proved, and
their wire equations, acyclic and in order, to have the netlist's values
as their only solution (`Design.printed_step_wf` and its kin,
`Plan.solution_unique`, *Theorems* item 6), and so are
the names: every identifier the module declares is made by
`Verilog.fresh` (sanitized, then `_1`, `_2`, … after it while taken), in
`Verilog.portNames` (ports and leaves) and then `Verilog.wireNames`
(wires and the loops' variable), and all are distinct from each other
and from the reserved words (`Verilog.names_fresh`,
`Tuna.Proofs.NetlistNames`).

**The testbench** (`Tuna/Backend/Testbench.lean`, `tuna testbench <design>`, and
`cpp--bin testbench` for the designs of `Test/Cpp.lean`) is a C++
harness for Verilator's model of what `tuna verilog --flatten --externs`
prints (`verilator --cc --prefix Vtuna --public-flat-rw`), so that the
SystemVerilog is run as the C++ simulator is and its trace compared
byte for byte with the cycle semantics'. It is the simulator's prelude
(`Cpp.prelude`, verbatim: the stimulus reader, `fit`, `run_events`,
`bracket`, `read_args`, `bits`, `wide`, `hex`, `entries` and its digest)
and the design's `describe()` (`Cpp.describeCode`, which the simulator
prints too), then the harness: it takes the simulator's command line,
`[cycles] [--stimulus file]`, with the same errors, and drives the model
through its ports and reads it through its signals by the names the
emitter chose (`Verilog.Emitted`: ports, leaves, each clock's fire wires
and the methods of its schedule), as Verilator writes them in C++ (`__`
becomes `___05F`, `Testbench.verilatorName`). A signal of up to 64 bits is
an integer and a wider one a `VlWide` of 32-bit words, which `vl_u128`
and `vl_wide` read into the prelude's types, so `wideOps` and
`wideState` print with the same `hex`. A tick of a clock `c` sets the
tick's inputs (enables and arguments of the action methods, arguments of
the value methods) and synchronous resets, every asynchronous reset low,
and evaluates: the cycle's circuits are combinational in the state the
cycle started in and those inputs, and the harness reads there which
rules fired (`<rule>_fired`) and what the outputs of `c`'s schedule
returned (`<m>_ret`, `<m>_ok`). Then the rising edge of `c`, in one
evaluation with the asynchronous resets the tick asserts, so that a
register or module sensitive to `posedge c or posedge arst` takes the
reset at the edge, as the commit does, and not before the circuits are
read; then `c` falls. An `async rs` event raises the reset's port,
evaluates, lowers it and evaluates, with no clock edge. The state after
each event is a line per register (one of 0 bits has no signal) and per
memory (its entries copied into the simulator's `std::array` and printed
by `entries`). What the RTL cannot show, the Lean side leaves out, in one
place (`Cpp.runEvents` with `rtl`, `tuna run --rtl`, which `--plain`
may accompany): the reasons of failures, since the circuits say whether
a rule fired or a method succeeded and not why (`failed d e`, `get
failed`), and the state of externs, which their modules keep in a form
of their own (*Agreement*). Verilator and its runtime are compiled with
the dev shell's `c++` (Verilator's makefile defaults to `g++`, here the
system's, with which a program built against the Nix store's Verilator
aborts at its start, `stack smashing detected`).

**RTL targets.** For every row of `SIMS` in `BUILD`, `rtl-<name>` is the
testbench built by Verilator (`--cc --exe --build -Wall`) with the
design's SystemVerilog and its library modules (`verilog --externs`) and,
for the designs whose externs are their own, the modules of
`Test/*Externs.sv` (the row's C++ file with `.sv` for `.cpp`): `pipeline`'s
three byte functions, `resetDomains`' `accum`, `calls`' `acc` on its two
clocks and `wideState`'s `ring` of 256 bits, transcribed from the oracles
as the C++ ones are. `rtl-<name>-trace` compares its trace with `<program>
run --plain --rtl` for the row's cycles, byte for byte (`cmp`), and
`rtl-<name>-stim` does so on every stimulus of `SIM_STIMULI`, as it is,
cut to 3 cycles and padded to 12, as the `sim-*` targets do. Every
example and every design of `Test/Cpp.lean` is simulated, none left out,
and the design files of `SIM_FILES` (`examples/bram.tuna`,
`examples/cpu.tuna`, `examples/fsm.tuna` and `examples/decode.tuna`): a row names its design by a name of its program's
registry or by a file (`$(location :example-files)/examples/bram.tuna`, the
filegroup having the images the file names), with the cycles it is compared
for, 35 traces and 12 stimuli. Before each run the test
writes the design's images (`<program> images <design> <dir>`) into a
directory and runs the testbench there, where its library instances'
`$readmemh` finds them when the model starts; Verilator reads them at run
time, so the `rtl-*` programs, built once, need none. `-Wall` makes Verilator's warnings errors; four
are left out, each spurious for the emitted text and said why in `BUILD`
(`PROCASSINIT`, a register's initializer, the only way to give a variable
an `always_ff` writes its power-on value; `PINCONNECTEMPTY`, a library
module's output left open on purpose; `DECLFILENAME`, a file of several
modules; `VARHIDDEN`, an instance named as a variable of its module), and
`UNUSEDSIGNAL` cannot arise with every signal public, so the emitted text
was checked for it apart, once: the only unused wires were those of the
write ports of a memory of 0-bit entries (`corners`' `m1_wa0`), no longer
printed; the other unused signals are state that only the trace reads,
inputs of a design that nothing reads (the clock of `aborts`, whose state
never changes) and the readiness arguments of the library's modules whose
readiness does not depend on them. Each `rtl-*` program builds in about
2 s and runs in milliseconds.

**Synthesis.** `synth-<name>`, for the same rows, runs Yosys on the same
SystemVerilog: `read_verilog -sv`, `hierarchy -check -top <name>`,
`proc`, `synth` for no device and `check -assert` (no multiple drivers,
logic loops or undriven cell inputs), as a smoke test that what the
emitter prints is hardware and that a synthesis tool reads it, whatever
slang and Verilator accept. It found that Yosys's front end reads
neither the assignment patterns `'{default: v, 3: x}` that memories were
initialized with (now an `initial` block, above) nor a function's
`return` (`random`'s `xorshift32` now assigns its name); no latch,
multiple driver or loop. Four rows have no target. Three for what their
modules are: `dma` and `clockDomains`, whose library module `ddr`
transcribes a specification whose reset empties all `2 ^ 16` words of
its memory at once, which no RAM does (`2 ^ 21` flip-flops), written with
what Yosys does not read (assignment patterns, whole unpacked arrays
assigned); and `calls`, whose test module counts the ticks of two clocks
in one register, as its specification does. One for time: a memory
synthesizes to flip-flops for no device, as its reads are combinational,
and `wideState`'s 512 entries of 256 bits (`2 ^ 17` flip-flops) took
about 30 s, most of the suite's run, so it is left out until memories
map to a device's RAM (*Cost*, *Next steps*); the others take a few
seconds at most. A synthesis runs where the design's images are written,
as the testbench does, since Yosys reads a `$readmemh` file when it
elaborates.

**Block RAMs.** The library's `bram` (*Externs*) is a module in the form
synthesis tools map to a device's block RAM, and `synth-bramTest-ice40`
checks that they do: Yosys's `synth_ice40` of `bramTest` (a RAM of `2 ^
9` words of 8 bits and a ROM of `2 ^ 8` words of 32 bits booted from its
image, `INIT_FILE`) has `SB_RAM40_4K` cells, 2 of them, and 64
flip-flops, those of the design's registers and of the logic that keeps a
read and a write of one address in one cycle read-first, where the RAM
alone would be 4096 as flip-flops: `2 SB_RAM40_4K, 55 SB_DFF, 9
SB_DFFSR` of 197 cells, in half a second. A memory (`mem`) is still an
array that synthesizes to flip-flops, its reads combinational; a design
that wants a block RAM uses `bram`, whose read is registered as a block
RAM's is.

### Cost

Circuits are trees, as Kôika's are in Coq, and the compiler shares their
subcircuits in memory. As trees, the logs of a schedule grew
exponentially with its length when each item's log copied the one before
it: with `k` rules that each read and write one register
(`Test/Chain.lean`), each wire of the log after a rule reads the same
wire before it three times, and the last rule's `fire` had 1.2 × 10⁷
gates at `k = 14`. The log after each item is named instead (a stage,
*The compiler*), so the circuits of a schedule grow with its length, and
the compiler, the evaluation and the emitter take time linear in it:

- Logs are tables, so each wire is built once, and so are their values;
  the stages are kept last first and reversed once.
- Evaluation (`Compiled.step`, `outputs`, `fired`) evaluates each stage's
  circuits once, in the values of the previous stage's log. `step`
  evaluates the stages before it builds the next state, a function of the
  leaf (`FlatModule.stepFrom`, not inlined, and `step` itself without a
  match on the flat module, whose alternative the compiler would take an
  argument more and evaluate the stages at every read of a leaf).
- Equality of circuits (`Circuit.decEq`, by `fastBeq`) compares pointers
  at every level, not just at the top, so it never walks into one object
  twice; it first compares the top two levels (`Circuit.shape`), so that
  the scheduler's `L ∨ (fire ∧ ℓ)` tells `L` from `ℓ` at once.
- The emitter converts each stage's circuits in a context of their own,
  looking a circuit up among those of its stage by a hash of its top five
  levels and that equality, so it converts a shared subcircuit once and
  finds it again without walking it; a `prev*` wire is the node of the
  previous stage's wire. Its netlist is updated in place.

On the chain, `Compiled.step` took 6.2 s at `k = 16` and 56 s at 18,
three times as long per rule; it now takes 0.17 ms at 18, 0.8 ms at 100,
6.6 ms at 800 and 32 ms at 3200. `Design.toVerilog` takes 0.5 ms at 18,
1.9 ms at 100, 16 ms at 800 and 70 ms at 3200 (89 ms before), of which
compiling is 0.6 ms at 100 and 28 ms at 3200 (47 ms when the list of
`fire` wires was appended to rule by rule). Chains whose rules repeat
every 64, whose wires the emitter told apart only by walking them to
where the chain starts (0.8 s at `k = 1600`), take 31 ms at 1600.

What remains: within a stage, circuits are still trees, which `eval`
walks once per use of a subcircuit (an `ite`'s condition in every wire it
multiplexes, a value bound by `let` and used twice, `fire` in every wire
of the stage's log); a table is read in time linear in the position, so
evaluating a stage takes its size times the length of the scope at
worst; and `beq`, the specification of equality, walks circuits as trees,
which only proofs and tests of small circuits use. Equality also walks two
equal circuits built apart, as far as their copies go.

Of the hardware, the `synth-*` targets check that Yosys synthesizes each
design for no device, not its size or speed. What the certificate
(*Certificates*) buys was measured on an iCE40 HX8K: Yosys's `synth_ice40`,
then `nextpnr-ice40 --hx8k --package ct256 --freq 200`, the circuits under
the static certificate against those keeping every check, both merging a
port's writes by priority and folding nothing (Kôika's compiler, but for
the certificate), the medians of eight placement seeds:

| design | Fmax, certified | Fmax, every check | logic cells |
| --- | --- | --- | --- |
| `fsm` (three exclusive rules) | 154.3 MHz | 154.3 MHz | 60 / 60 |
| `decode` without `clear` (sixteen exclusive rules on `op.rd1 == K`, each writing `acc.wr0` and `op.wr1`) | 113.6 MHz | 113.2 MHz | 189 / 190 |
| `decode` (`examples/decode.tuna`, `clear` first, conflicting with all sixteen) | 98.4 MHz | 85.9 MHz | 240 / 249 |

The critical path of the decoders runs from `op` through the rules'
adders and the merged log's data multiplexers into `acc`, about 9.8 ns of
which two thirds are routing, and not through the `fire` wires. When
every pair is certified the certificate's effect is nil, Yosys finding
the redundancy of constant compares on one register itself; when an item
that is not certified precedes the certified ones, as `clear` does, it
keeps a check chain alive at the leaves it calls, and the certificate
gains about 15%. Checks per item (each rule's against the items that may
conflict with it rather than the whole log) measured about 5% more on
`decode`, within the noise, and are deferred. The one-hot merge of the
log's data (Bluespec's exclusivity-aware multiplexer, `LeafLog.mergeGated`,
*The compiler*, `Flags.onehot`) and the fold of a rule's own write flag
out of its check (`Circuit.andFoldS`, *Circuits*, `Flags.foldFire`) are
in, with the certificate, as `Flags.optimized`: on `decode` certified
they take 240 cells to 219 and about 98 MHz to 101, the fold giving most
of the frequency and the merge the area, and the 16 fire wires' chain
through `clear` stays the critical logic; `fsm` loses one cell. The
seeds spread the figures by about ±8%. `timing-fsm` and `timing-decode`
(`TIMING` in `BUILD`) reproduce one seed of each design, the default
(`tuna verilog`: optimized, `Flags.optimized`) against `--no-opt` (the
design as written under `Flags.plain`, Kôika's compiler as it was),
printing their frequency and cells and asserting neither; with seed 1,
`fsm: optimized 154.27 MHz, 59 LCs; no-opt 154.27 MHz, 60 LCs` and
`decode: optimized 97.45 MHz, 219 LCs; no-opt 83.30 MHz, 249 LCs`.

## Simulator (C++)

`Design.toCpp` (`Tuna/Backend/Cpp.lean`, and `tuna cpp <example>`) prints a flat
design as one C++17 translation unit that simulates its cycle semantics in
`Mode.fjfj`, in the style of Cuttlesim (§3): a function per rule that
returns as soon as the rule aborts, a scheduler that calls them in order,
and a commit at the end of the cycle. Like the SystemVerilog emitter it
takes flat designs, which `tuna cpp` makes them by default (flattened and
optimized, as every command that runs or compiles a design takes it) and
with `--no-opt` only with `--flatten`; the designs of `Test/Cpp.lean`
are compared as they are, `cpp--bin --no-opt` (`SIM_CPP_BIN` in
`BUILD`), since flattening would inline the methods of a childless leaf
their simulator calls. A token compiles to nothing but its α. The mapping:

- **Values.** A value of `w` bits is computed in a `uint64_t` up to 64
  bits, an `unsigned __int128` (`u128`) up to 128, and above that in a
  `wide<w>`, the prelude's fixed-width multiword type (`Cpp.cty`): a
  `std::array` of `⌈w / 64⌉` 64-bit words, the least significant first;
  always the value in the low bits, those above 0. A `wide` has the C++
  operators that Tuna's map to (`~ & | ^ + - * << >> == < <=`: carries
  and borrows across the words, the schoolbook product cut to `w` bits,
  shifts by any amount, 0 at `w` or more), each keeping the value to its
  width, so those operators print as the same C++ at every width, and
  conversions between widths (`zext`, `slice`, `concat`'s operands) are
  casts, which zero-extend or keep the low bits. What differs on a `wide`:
  `tuna::sext(a, n)`, `tuna::ashr(a, b)`, `tuna::slt`, `tuna::sle`, the
  bit test `tuna::sel(a, b)` (0 at `w` or more), and a shift by an amount
  that is not a constant, `(a << b)`, without the narrower types' test of
  the amount against the width; an amount or a bit position of more than
  128 bits is `tuna::amount(b)`, a `uint64_t` that saturates. A literal
  lists its words, the least significant first, those of 0 at the top
  left out: `wide<200>{0x1ull, 0x2ull}` is `2 ^ 65 + 1`. Values are held
  by value, a rule's on the stack (*Agreement*, known gaps).
- **State.** `struct state_t`: a field per register, of its value's
  type, and a `std::array` per memory (of `wide` entries above 128
  bits), at the design's initial values: a memory's constructor fills it
  with one value, copies every entry from a table, or, when fewer, fills
  it with the most common value and writes the entries that differ from
  a table of addresses and values (`Mem.image`, as the SystemVerilog
  chooses).
- **Logs.** `struct log_t`: Kôika's log for each leaf that some rule or
  method writes (the others cannot conflict): `rd1`, `wr0`, `wr1`,
  `data0`, `data1` per register (`RegLog`; `rd0`, which no rule asks for,
  is not kept), the same with the writes' addresses per memory (`MemLog`),
  an enable and an argument per action method of an extern (`ExternLog`).
  The model keeps `log`, Kôika's `L`, and `acc`, `L ⊎ ℓ`, Cuttlesim's
  accumulated rule log: reads check `log`, writes check `acc`, and a port-1
  read forwards `log`'s port-0 write (by address for a memory), never the
  rule's own.
- **Rules.** `bool rule_<r>()` evaluates the body in evaluation order:
  each check is a statement where `Body.cycleEval` makes it, each value an
  expression over constants and `const` locals, which the rule cannot
  change (`state` changes at the commit, `log` between rules). On a
  conflict, an `abort`, α (a flag per instance that a path of the rule
  calls twice, `maxCalls`) or an extern that refuses, it records the
  failure as `Failure.format` prints it and returns `false`. The rule's
  static footprint, the leaves whose `acc` entry it may change, is
  committed (`log = acc`) when it succeeds and rolled back (`acc = log`)
  when it fails after changing `acc`; a failure before that just returns.
  Checks that what is known on every path decides are left out: reads of a
  leaf nothing writes, a check of `log` that passed before, α at a first
  call (a second certain one fails outright), and code after a certain
  failure; operators on constants fold with the IR's own `eval`. A value
  method in the top module's schedule is a function like a rule's that
  returns the value, and fails with `valueMethodWrites` after an action
  call; an action method likewise.
- **Ticks.** `cycle_<c>(inputs, resets, report*)` is `Design.tick` of `c`:
  it empties the logs, runs the items of `c`'s schedule in order (`inst`
  does nothing in a flat design, `value` reads the method with the
  argument in `inputs`, `action` calls it if `inputs` drives it), then
  commits: a register on `c` takes `init` if its reset is asserted, else
  its `wr1`, else its `wr0`; a memory on `c` applies port 0, then port 1;
  every extern applies its action calls in method order, then `tick c`,
  then, if one of its methods is on `c`, the asserted resets of `c`
  (`Module.externResets`). `report` has the rules that fired and failed,
  and what the environment got. `async_reset` is `Design.asyncReset`: the
  registers with the reset, and the externs with a method on a clock it
  is declared on.
- **Externs.** `struct externs` has, per extern instance, a virtual method
  per value method (`bool e_m(arg, ret&)`, the argument and the result of
  `w` bits each in `w`'s type, a `uint64_t`, a `u128` or a `wide<w>`),
  two per action method (whether
  a call would succeed in the state the cycle started in, and the call,
  applied at the commit or refused), and `e_tick`, `e_reset`, `e_show`.
  The defaults are stubs: value methods return 0, every method succeeds and
  changes nothing, and the state prints as `()`. An instance of a library
  extern (its name the library's, its interface the library's on its
  clock) is bound to the extern's C++ provider instead (*Externs*):
  `externs` holds a member of the provider's class, and the instance's
  methods call it, `e_tick(c)` only when `c` is the instance's clock, and
  `e_reset` whenever the commit or `async_reset` presents it a reset,
  which is only one of the instance's clock. A program supplies
  its own externs, or overrides a provider's, by defining `TUNA_NO_MAIN`,
  including the model and calling `tuna::run`. An extern's failure is
  reported as `in e.m: abort`.

**The trace.** `tuna run --plain` (`Cpp.runEvents`) and the generated
program print the same trace: `initial` and the state, then per event a
line and the state after it, a line per register, memory and extern by
path, values in Lean's `BitVec` notation (`0x2a#8`), a memory as its first
256 entries and the digest of all of them, an extern as it prints itself.
The digest (`Cpp.memDigest`, and the program's `entries`) is 64-bit
FNV-1a over every entry in address order, each as the `(w + 7) / 8` bytes
of its `w`-bit value, the least significant first (none at 0 bits), at
every width: from
`0xcbf29ce484222325`, each byte XORed in and the hash multiplied by
`0x100000001b3` modulo `2 ^ 64`, printed `#fnv64 0x` and 16 hexadecimal
digits: `rf = [0x11#8, 0x00#8, 0x00#8, 0x00#8] #fnv64 0xacd58afcaaf42074`.
So the comparisons see every entry of every memory, not only those
listed. A tick's line is `tick k c [put=0x05#8 halfv=0x03#8 rst]: fired a
b; failed d (why); get = 0x05#8; put ok`: `k` is the tick's number among the ticks of `c` (in a run of
cycles, its cycle); the brackets are what the environment did, left out if
nothing (`Stimulus.args`: the inputs driven, the outputs read with an
argument other than 0 and the resets asserted, each in declaration order);
the failures are left out if none; then what each output and input
returned (`TickOut.format`). An asynchronous reset's line is `async rstB`.
The formatted trace of `tuna run` shows the brackets on a tick's `cycle k
@c` line, and an asynchronous reset as `async rstB` with the state below
it. The program takes `tuna run`'s arguments, `[cycles] [--stimulus
file]`: without a stimulus it runs `cycles` cycles (5 by default), each a
tick of every clock in the order the design declares them, no input
driven, outputs read with argument 0, no reset asserted; with one, the
stimulus (below). A design and its flattening print the same states and
rules; only some failures' reasons differ (`Design.flatten_tick`).

**Stimuli** (`Tuna/Stimulus.lean`, `stimuli/*.stim`). A stimulus is a run
of the cycle semantics written down in design terms, a list of
`CycleEvent`s, which `tuna run --stimulus <file>` and the generated
program's `--stimulus <file>` both read and run. It is a plain text file,
one event per line:

```
# A word that starts with `#` starts a comment, to the end of the line.
tick clk put=0x05#8 halfv=3 rst   # drive put with 0x05#8, read halfv with 3, assert rst
tick clk                          # a tick of clk with no inputs and no resets
async rstB                        # the asynchronous reset rstB, between ticks
```

- Words are separated by spaces, tabs and carriage returns; a word that
  starts with `#` starts a comment (so `0x05#8` is a value, `#8` a
  comment); empty lines are allowed; lines count from 1.
- `tick c item…` is a tick of the clock `c`. An item `m=v` drives the
  input (an action method of the top module) `m` with `v`, or reads the
  output (a value method) `m` with the argument `v`, an input first if a
  name is both; a bare `r` asserts the reset `r`. An output not listed is
  read with argument 0 and an input not listed is not driven, as without
  a stimulus (`TickEnv.silent`), and a reset not listed is not asserted.
  Each may be listed once per line, and only on a tick of its own clock:
  anything else would do nothing, and is an error.
- `async r` is `Design.asyncReset r`; `r` must be declared asynchronous.
- Values are the IR's literals: decimal, `0x` or `0b` digits, optionally
  `#w`, or `tt`. A value with a width (`0x05#8`, or a binary literal,
  which has as many bits as digits) must have the method's argument
  width, and every value must fit in it; one without takes it.
- Without a cycle count the run is the stimulus. With one, `n`, it is the
  stimulus as a run of `n` cycles (`Stimulus.fit`): its longest prefix in
  which no clock ticks more than `n` times, then ticks with nothing driven
  or asserted that bring every clock to `n` ticks, in the order of their
  numbers and, for one number, in declaration order. So `n` cycles without
  a stimulus are `fit` of the empty stimulus (`Stimulus.cycles`), and a
  stimulus of those ticks gives the same trace.
- Errors are reported with the file and the line, `tuna: io.stim:3: put
  takes bits 8, not 0x05#4`, exit code 2; the program prints the same
  after its own name. The messages: `expected tick or async, found w`,
  `expected a clock after tick`, `no clock named c; the clocks are …`, `no
  input or output named m`, `no reset named r`, `m needs a value, m=v`, `r
  is a reset, asserted without a value`, `x given twice`, `x is on clock
  c', not c`, `expected a name before = in w`, `expected a value after
  m=`, `v is not a value`, `m takes bits w, not v`, `v does not fit in w
  bits`, `async takes one reset`, `r is synchronous; assert it on a tick
  of c'`.

The generated program reads a stimulus with a reader of its own in the
prelude (`parse_stimulus`, `fit`, `bracket`, `read_args`, standard
library only) against the design's names (`describe()`), a value of any
width into `bits`, its words, computed in as many as the method's width
needs, and
`model::event` drives `cycle_<c>` with a tick's `inputs` and `resets`, or
calls `async_reset`.

**Supported:** every operator at every width, in state, values and
methods; memories of up to `2 ^ 20` entries, the limit of every
backend (*Agreement*); any number of clocks;
synchronous and asynchronous resets, asserted by a stimulus; externs,
through `struct externs`, and the library's through their providers. Not supported: `Mode.strict` (its
β is a dynamic check that flattening does not preserve, so
well-formedness checks it statically), and designs that are not flat
(`Design.toCpp` reports them).

**Tests.** `Test/Cpp.lean` checks names, values, the plain trace, a
golden of `collatz`'s model, a function per rule and per clock for every
example, and what is not supported. The `sim-*` targets compile the model
of every example without externs, flattened, with `-Wall -Wextra
-Werror`, and compare its trace for 8 cycles with `tuna run --plain
--flatten`, which makes the comparison exact, reasons included; likewise
`pipeline` and `resetDomains`, with their oracles written in C++, and for
32 cycles the designs of `Test/Cpp.lean`, against `runPlain`: every
operator at widths from 0 to 128 (`ops`), and at 129, 192, 256, 300 and
512 bits (`wideOps`: shifts by amounts beyond the width, of 10, 100 and
200 bits, one huge with a small low word, and by constants at the words'
boundaries, sign extensions, slices and concatenations across the words'
boundaries and slices beyond the width, products that overflow, signed
comparisons of values that differ in the top bit only, bit tests beyond
the width, conversions from and to the narrower types), port conflicts,
forwarding by
address and α (`ports`), the top module's methods and a childless leaf
(`methods`), an extern's ports, readiness and resets on two clocks, with
a method on each, its oracle in C++ (`calls`), what the code generator
could get wrong (`corners`), and a memory of `2 ^ 12` entries of 16
bits with sparse initial contents, written through both ports nearly
always beyond the 256 entries the trace lists, which the digest alone
shows, and read back into a register (`bigMem`), and `wide` values in
state, methods and externs: a register of 512 bits, a memory of 512
entries of 256 bits with sparse initial contents written beyond the 256
entries the trace lists, an input of 200 bits read through port 1 in its
cycle, an output that takes 200 bits and returns 512, and an extern whose
methods take 300 and 192 bits and return 256, its oracle in C++
(`wideState`), and the library's block RAM and ROM (`bramTest`); for 80
cycles `dma` and `clockDomains`, whose externs are the library's, on one
clock and on two, the providers against the specifications (*Externs*);
and the design files of `SIM_FILES`: for 40 cycles `examples/bram.tuna`, a
ROM booted from `fixtures/cpu.mif` copied into a RAM, and for 150
`examples/cpu.tuna`, the CPU that runs that image to its `HLT` (*A larger
example: the CPU*), for 40 `examples/fsm.tuna`, the state machine of
*Certificates*, and for 40 `examples/decode.tuna`, the dispatch of
*Cost*. The `sim-*-stim`
targets run the stimuli of `stimuli/` on both sides, as they are, cut to
3 cycles and padded to 12, and compare the traces: `io` (its input, and
`get` forwarding the value put), `twoClocks` (interleaved clocks, a
synchronous reset and an asynchronous one, as an event and sampled at a
tick), `calls` (the extern sampling a synchronous reset after its calls
and an asynchronous one after its tick, and an output with an argument on
the second clock), `methods` (outputs read with arguments), `corners` (an
input and an output wider than 64 bits, in every notation), `wideState`
(its input of 200 bits and its output's argument, in every notation), `dma` (72
cycles, the reset asserted at the 40th), `clockDomains` (its two clocks
interleaved unevenly, the externs of each moving at its ticks only, the
synchronous reset of the slow one asserted twice and the asynchronous one
of the fast one as an event and at a tick, each resetting the externs of
its own clock and not those of the other) and `resetDomains` (an
accumulator on each of two clocks, every reset of both kinds asserted at
a tick and as an event while the other domain's accumulator holds
something, which it keeps) and `bramTest` (a write from the input that
conflicts with the design's own, one that does not, and a reset that puts
the design's registers back and reaches neither memory) and `fsm` (its
counter loaded, through state 3 and `stall`, and a reset that wins over a
load) and `decode` (its operand fed, `clear` firing while it is `0xff` and
the opcode's rule failing at `acc`, and a reset that wins over the rules
and over the input). `sim-stim-errors` checks that both report
every error alike, `cli-stimulus` runs `tuna run --stimulus`, and
`Test/Stimulus.lean` checks the reader, `fit` and the driver. The
simulator is not verified, as the SystemVerilog printer is not (the
netlist it prints is, theorem 6).

## Externs

An extern is bound by name. A design, written in Lean or in a `.tuna`
file, declares an instance of the extern it means and the interface it
expects (`Module.extern name I`, `extern mem = ddr : {…}`), and the
environment supplies a meaning for that name. As in the Kôika prototype
(`Koika.Std.Extern`), an extern has three targets:

- a **Lean specification**, a hand-written `Denot` (its state, its
  methods, `tick c`, `reset rs`, `format`), which the oracle gives the
  semantics, so that `tuna run` and `tuna fire` interpret it;
- a **C++ provider**, a class of `cpp/tuna_externs.hpp` in namespace
  `tuna::ext` with the same state and the same results, which the
  simulator calls (*Simulator (C++)*), so that `tuna run --plain` and the
  simulator can be compared cycle by cycle;
- a **Verilog module** of the extern's name, which the SystemVerilog
  emitter instantiates (*SystemVerilog*): for a library extern, the
  library's module (`Extern.verilog`, `sv/tuna_externs.sv`), and for
  another, one the synthesis or RTL simulation flow supplies (for the
  test designs, `Test/*Externs.sv`, beside the C++ of `Test/*Externs.cpp`).

**The library** (`Tuna/Externs.lean`) is a list of blessed externs
(`Externs.all`), each a name, a one-line summary, an interface and a
`Denot` per parameters and clock, and the provider's class. An entry may
be generic in its widths: its `fit : Interface → Option Params` says
whether a declared interface has its shape and with which parameters
(`Params := List (String × Nat)`, by name), and its `iface : Params →
String → Interface` and `denot : (p : Params) → (c : String) → ExternArgs
→ Denot (iface p c)` are those of an instance with those parameters, on
that clock, with that instance's arguments. A design declares a library
extern with concrete widths, as it chooses the clock: `extern dmem = bram :
{ value read_resp : unit -> bits 8 @clk; action read_req : bits 9 @clk;
action write : bits 17 @clk }` is `bram` with `A = 9` and `D = 8`
(`Extern.clockOf?` finds the clock, then `fit` the parameters, and the
interface must be `iface` of them on that clock exactly). `tick`, `random`
and `ddr` are the case of no parameters: their `fit` accepts every
interface with `[]`, and the interface must be the one of fixed widths. A
library extern is generic in its clock: `Extern.iface c` has every method on the clock `c`, and
`Extern.denot c` counts the ticks of `c` and ignores those of every other
clock (its `tick c'` changes nothing unless `c'` is `c`). A design picks
the clock by the interface it declares, which must have all its methods
on one clock, any one: `extern t = tick : { value count : unit -> bits 32
@sys }` is the library's `tick` on `sys` (`Externs.soleClock?`,
`Extern.clockOf?`, `Externs.findIn`). `Externs.oracleWith own` is the
oracle of a table `own` of externs of fixed interfaces (an example's
own), then of the library on the clock of an instance's methods
(`Externs.table c`, as `Oracle.ofList` takes it), and `Externs.oracle` is
it with no table of its own. Every reset presented to a library extern
puts it back in its initial state, whatever the reset's name; which
resets are presented to it is the design's to say, by the rule of the
semantics: those declared on the instance's clock, and no other
(`Module.reset`), synchronous ones at the commit of a tick of that clock
in which they are asserted and asynchronous ones there and at once. So in
`clockDomains` the reset of `slow` resets `mem` and `st` and not `ft` and
`rng`, on `fast`, and the reset of `fast` the other way round, in `tuna
run`, in the simulator and in the SystemVerilog alike. Value methods
never fail, so `Oracle.TotalOn` holds and the compiler's theorem applies;
an action method may refuse, which aborts the rule that calls it. The
externs have state that `tick` changes, so they are not
`Denot.CallDriven` and one rule at a time does not explain their cycles.
`tuna externs` prints each with the declaration a design file makes to
use it, on the placeholder clock `@c` (`Externs.placeholder`), and says
that the clock is the design's to choose; for one generic in its widths,
its shape (`Extern.shape`) and the declaration of one instance
(`Extern.sample`, `bram` with `A = 8` and `D = 32`):

- `tick : { value count : unit -> bits 32 @c }`: the number of ticks of
  `c` since the start or the last reset, modulo `2 ^ 32`.
- `random : { value value : unit -> bits 32 @c; action seed : bits 32
  @c }`: Marsaglia's xorshift32, from `0x12345678`, a step at every tick
  of `c`. `seed v` replaces the state with `v` (`0x12345678` if `v` is
  0) at the commit, before the tick advances it, so the next cycle reads
  `xorshift32 v`.
- `ddr : { value valid : unit -> bool @c; value data : unit -> bits 32
  @c; action deq : unit @c; action read : bits 16 @c; action write
  : bits 48 @c }`: a memory of `2 ^ 16` words of 32 bits behind a read
  queue of 4 and a write queue of 2, with a latency of 4 cycles of `c`
  (`Ddr.latency`, `readDepth`, `writeDepth`). `read a` refuses when the
  read queue is full; it gets the word at `a` as it is at the commit of
  its cycle, and the response is ready 4 cycles later, `valid` and its
  `data` (0 when none is) at the head of the queue until `deq`, which
  refuses when no response is ready. `write (a ++ d)`, the address above
  the data as a memory's write, refuses when the write queue is full; it
  changes the word at the commit, so reads of later cycles see it, and
  holds its place for 4 cycles. A reset empties the queues and the
  memory. The methods are in the order in which a cycle's calls make
  sense, since method order is the order in which they take effect
  (*Semantics 2*): a rule may read `valid` and `data` only before any rule
  of the cycle called an action method of the instance, then `deq`, `read`
  and `write` follow in that order, each at most once. So a cycle's rules
  are those that read and dequeue the response, then the one that reads,
  then the one that writes, and a read does not see the write of its own
  cycle. Readiness is asked of the state the cycle started in (a read
  refuses in the cycle that frees its place by a `deq`) and is ordered
  (`Ddr.ready_ordered`: a later method accepted on a state is accepted
  after an earlier one), so the commit applies every call a rule made.
  `format` prints the queues and the first 8 words written, on one line.
- `bram : { value read_resp : unit -> bits D @c; action read_req : bits A
  @c; action write : bits (A + D) @c }`, generic in its widths, `A` from 1
  to 20 bits and `D` from 1 to 64: a synchronous block RAM of `2 ^ A` words
  of `D` bits, as an FPGA's is, with one read port whose output is a
  register and one write port; without `write` it is a ROM, the same
  entry (`fit` accepts both shapes, `Bram.writable`). Its state is the
  words that are not 0, by address in order, and the output register:

  | method | takes effect | what |
  | --- | --- | --- |
  | `read_resp` | reads the state the cycle started in | the output register, 0 at the start |
  | `read_req a` | at the commit | the output register becomes the word at `a` |
  | `write (a ++ w)` | at the commit, after `read_req` | the word at `a` becomes `w` |
  | a tick | | nothing |
  | a reset | | nothing: neither the words nor the output register |

  So a read is seen from the cycle after it and holds until the next read;
  a read and a write of one address in one cycle read the word the write
  replaces (read-first), since method order is the order of effect; a
  word never written reads its image's word or 0; neither action refuses,
  so it is `Denot.CallDriven` (`Bram.callDriven`) and one rule at a time
  explains its cycles. **No reset**: a block RAM has none, so no reset
  reaches its words or its output register, in the specification, the
  provider and the module alike; the design's registers carry the state a
  reset must clear. The words start as the image of the instance's
  argument `image` (`= file "cpu.mif"` or contents on its declaration,
  *Concrete syntax*), every word it does not give 0; an image with an entry
  past the last word or a word of more than `D` bits is an error of
  elaboration, and in a design written in Lean makes the instance unbound
  (`Bram.checkArgs`), as does any other argument. `format` prints the
  output register and the digest of every word, `(out 0x13#8, mem #fnv64
  0x…)`, the digest a memory of the same words has (`Externs.fnvWord`,
  `Cpp.memDigest`), so that the trace shows every word without listing
  them each cycle.

The pipeline's byte functions stay the example's own (`pipeline.table`):
they are particular to that design, and the library is for externs that
many designs share.

**Binding.** A design file runs under `Externs.oracle`; an example runs
under its own oracle, the library's after its own externs
(`Examples.Entry.withExterns`, which puts the example's table first in
`Externs.oracleWith`). `Entry.externs` lists the names and interfaces the
oracle covers besides the library, and `tuna check` holds the design to
them and to the library (`Externs.unbound`): every extern instance that
is neither one of them nor a library extern on one clock is an error,
`unbound extern: path = name: …`, counted in the summary line and making
the exit code 1 like a problem, since such a design cannot run or
simulate (its calls abort in `tuna run`, and the simulator's stubs do
nothing). The message says that there is no extern of that name, with the
library's names, or how the interface differs from that of the extern of
that name: for a library extern, that its methods are on more than one
clock (`methods on more than one clock, clk, sys, where random's are on
one`), then, on the clock of its first method, the methods missing or
extra, their order, and per method its argument or result (`value data
must return bits 32, not bits 16`); for an example's own, the same and
per method its clock. An instance with arguments its extern does not take
(`Extern.checkArgs`; an example's own take none) is unbound too, with
why: `t = tick: takes no arguments, and is given depth`. The oracle and
the backends bind an instance by its name and interface, whatever its
arguments, and give the arguments to the specification and to the
provider, so that this check is the one place that holds an instance to
the arguments its extern takes. `tuna cpp` binds an instance whose name is the
library's and whose interface is the library's on its clock
(`Cpp.program` with `Externs.all`, `Externs.findIn`) to its provider: the
generated `externs` holds a `::tuna::ext::ddr mem_impl`, and its methods
call `mem_impl.valid(arg, ret)`, `mem_impl.read_ready(arg)`,
`mem_impl.read(arg)`, …, `on_reset()` at every reset presented to the
instance (by the commit of a tick of its clock and by `async_reset`, as
`Module.externResets` and `Module.reset` say) and `show()`
(`Cpp.providerNames`), and `on_tick()` at the ticks of the instance's
clock: a provider knows no clock, and the generated `e_tick(clock_id c)`
calls `on_tick()` only if `c` is the instance's clock, so two instances
of one provider on two clocks each tick with their own. The program
includes `tuna_externs.hpp`, which the `tuna-externs` library of `BUILD`
exports to the `sim-*` binaries. The other instances keep the stubs, and
a program can still override any method with `TUNA_NO_MAIN`. The provider
of an extern generic in its widths is a class template of its parameters
(`Extern.cppParams`): an instance of `bram` is a `::tuna::ext::bram<9, 8>
ram_impl`, its words a `std::vector` and its output register a
`uint64_t`, and one with an image is constructed with it, as the
generated code embeds a memory's contents: `bram<8, 32>
rom_impl{{0x0ull, 0xa20ull}, …}`. Its `show()` prints what `format`
prints, the digest of every word by the same FNV-1a, word by word, as the
generated `entries` digests a memory.

**SystemVerilog.** Every library extern has a module named as it
(`Extern.verilog`), a direct transcription of its `Denot`: the same state
variables (a list as an array of places and a length, the places at and
above the length 0), the same results, the same update order. The port
convention (`Verilog.libraryPorts`), in this order:

- `clk`, the instance's clock; `rst`, a synchronous active-high reset;
  `arst`, an asynchronous active-high reset;
- per value method `m`: `m_arg` (left out when `m` takes unit) and
  `m_ret`;
- per action method `m`: `m_rdy_arg` (left out for unit) and `m_rdy`,
  whether `m` would accept that argument, then `m_en` and `m_arg` (left
  out for unit), the call the cycle commits.

Results and readiness are combinational functions of the state the cycle
started in, never of the cycle's enables, as the cycle semantics asks
them of `R`. At a rising edge of `clk` a module applies the enabled calls
in method order, each to the state the one before left and skipped if
that state refuses it (`ExternLog.apply`), then the extern's tick, then,
if `rst` or `arst` is high, puts the initial state back, which wins over
the calls as in `Module.commitExtern`; a rising edge of `arst` puts it
back at once too, as `Design.asyncReset` does: `always_ff @(posedge clk
or posedge arst) if (arst) … else if (rst) … else …`, the reset values
being the specification's initial state, as the registers of a design are
written (*SystemVerilog*). So `tick` adds one; `random` takes the seed
(`0x12345678` for 0) and then steps xorshift32; `ddr` dequeues, appends
the read with the word the memory holds before the cycle's write and a
count of 4, writes the memory and appends the write's count, then counts
every read down to 0 and every write down and out of its queue, each call
refused when its queue is full or no response is ready, as `Ddr.State`
does; its reset clears the queues and the `2 ^ 16` words.

`bram`'s module, `tuna_bram` (`Extern.module`), is written in the form
synthesis tools map to a block RAM rather than as a transcription of
lists, since its state is an array already: `module tuna_bram #(parameter
int ADDR = 8, parameter int DATA = 32, parameter INIT_FILE = "")`, the
ports of `libraryPorts` of the RAM's interface with those widths, `logic
[DATA-1:0] mem [0:(1<<ADDR)-1]`, an `initial` block that reads `INIT_FILE`
with `$readmemh` if it names one and otherwise sets every word to 0, and at
`posedge clk` `if (read_req_en) out <= mem[read_req_arg]; if (write_en)
mem[write_arg[ADDR+DATA-1:DATA]] <= write_arg[DATA-1:0];` in an `always`
(the `initial` block writes `mem` too, as for the memories of a design),
the read before the write, so read-first; `read_resp_ret` is `out`, the
readiness ports `1'b1`, and `rst` and `arst` are not read, as no reset
reaches a block RAM. The emitter sets an instance's widths, `tuna_bram
#(.ADDR(9), .DATA(8)) ram (…)` (`Extern.verilogParams`), and the ROM's
ports are the RAM's (`Extern.moduleParams`), its write idle. An instance
with an image has `.INIT_FILE("<module>_<instance>.hex")`
(`Verilog.imageFile`), a file without a directory, which `tuna images
<design> <dir>` writes into `dir` (`Emitted.images`, `MemFile.toHex`)
with every word of the memory, since Yosys does not see the words that a
`$readmemh` of a sparse file would leave to a loop before it; a simulation
or synthesis runs in that directory. Since every action of `bram` accepts
every call (`Extern.alwaysReady`), the readiness a design asks of an
instance is `1'b1` and not a port, so a design may call `read_req` with
several addresses, which the one `read_req_rdy_arg` port could not take.

The emitter binds an instance to the module when `tuna cpp` would bind it
to the provider (`Externs.findIn`): `clk` is the design's port of the
instance's clock, `rst` the OR of the design's synchronous resets on that
clock and `arst` the OR of its asynchronous ones, in declaration order
(`1'b0` if it has none), the resets that reach the instance in the
semantics and no other, and every port of the module is connected: an
enable the design never drives to `1'b0`, an argument or readiness
argument it never drives to `'0`, an output it never reads left open
(`.valid_ret()`). The module has one argument port per method, so a
design that calls a value method of a library instance, or asks the
readiness of one of its action methods, with more than one argument (two
rules that call `rng.seed` with `a` and with `b`) does not compile:
`Design.toVerilog` says so (`rng = random asks whether seed would accept
2 different arguments, and the library's module random has one port
seed_rdy_arg for them`) and `tuna verilog` exits with 2. The instances of
other externs have numbered ports for a method called with several
arguments, and the same clock and reset ports as the library's (`clk`,
`rst`, `arst`, numbered per clock when they have several clocks), so that
a user's module is written once for every clock it is instantiated on, as
the library's are. `tuna verilog
--externs` appends the library's modules the design instantiates, in the
library's order, after a comment; `sv/tuna_externs.sv` is the modules
after a header, `Externs.verilogFile`, for flows that take the design and
the library apart (`buck2 run :verilog-externs--bin -- print` prints it).

The binding is exact on resets: the module and the specification are
reset by the same resets, those of the instance's clock, a synchronous
one at an edge of that clock at which it is asserted and an asynchronous
one at once and at every such edge, which is what a stimulus's `async r`
event and a tick asserting `r` are. So in `clockDomains` `rstSlow`
resets `mem` and `st` and neither `ft` nor `rng`, and `rstFast` the
other way round, in `tuna run`, in the simulator and in the modules.

**Verification.** The modules are simulated against the specifications
cycle by cycle, as the providers are: the `rtl-dma-*` and
`rtl-clockDomains-*` targets run Verilator's model of `tuna verilog
--flatten --externs` of `dma` and `clockDomains` for 80 cycles and on
their stimuli (`rst` asserted at the 40th tick of `dma`; the two clocks
of `clockDomains` interleaved unevenly, `rstSlow` asserted at ticks,
`rstFast` as an event and at a tick) and compare the traces with `tuna
run --plain --rtl`, byte for byte (*SystemVerilog*). The trace has no
line for an extern, whose module keeps its state in a form of its own,
so a module is compared through what its methods return to the design,
every cycle: `ddr`'s responses, which `sum` accumulates, its readiness,
which decides which rules fire, `tick`'s count and `random`'s values,
which the rules and the registers read; `bram`'s output register, which
`bramTest` and `bram` read into registers and outputs every cycle
(`rtl-bramTest-*`, `rtl-bram-trace`). Printing the modules' state as
`format` does would take a second printer of each specification, in
each module, kept in step by hand; what the trace leaves out is the Lean
side's to say instead, in one definition (*Agreement*). The
`verilog-externs` test reads `sv/tuna_externs.sv`, checks that it is
`Externs.verilogFile`, and that every module declares exactly the ports
`libraryPorts` derives from its extern's interface (direction, width and
name, in order); while it elaborates it checks the same of
`Extern.verilog`, and that every library instance `tuna verilog` prints,
in every example flattened and in a design that reads `ddr` only,
connects exactly those ports (the `ddr`-only design with `rst` and `arst`
from a synchronous and an asynchronous reset of its clock, and none from
the reset of its other clock); `Test/Verilog.lean` has `dma`'s module as
a golden, the error of two arguments for one port, and `--externs`, and
`Test/Externs.lean` the reset ports of `clockDomains`' instances. By
hand, with slang 12: `slang <file> --top <design> -Wextra` elaborates
`tuna verilog --flatten --externs` of every example and every design of
`Test/Cpp.lean`, with the modules of `Test/*Externs.sv` for those whose
externs are their own, and each module of `sv/tuna_externs.sv` and of
`Test/*Externs.sv` as the top, with 0 errors and 0 warnings (slang 12 has
no `-Wall`: it warns that the option is unknown). `-Weverything` adds,
besides the designs' own unused inputs, only warnings about the
convention itself: the `m_rdy_arg` inputs that a readiness independent
of its argument does not read, and outputs left open on purpose. Yosys
synthesizes `tick`, `random` and `bram` (the `synth-*` targets, with the
designs that use them), the last to a device's block RAM
(`synth-bramTest-ice40`); `ddr` it does not (*SystemVerilog*, Synthesis).

**Adding an extern** to the library: its specification in
`Tuna/Externs.lean` (an interface and a `Denot` for every clock `c`, and
for one generic in its widths every parameters `p` that its `fit` finds,
the interface's methods on `c`, the `Denot`'s `tick c'` acting only when
`c'` is `c`, value methods that never fail, a `format` that prints the
whole state on one line), the arguments it takes (`checkArgs`, and
`imageWidths` if an image initializes it), its module (`verilog`, with the
ports of `Verilog.libraryPorts`, reset to the initial state by `rst` and
`arst` as the others are, a generic one with its widths as parameters
that `verilogParams` sets, then `sv/tuna_externs.sv` printed again) and its
entry in `Externs.all`; its provider in `cpp/tuna_externs.hpp`, a class
named as the entry (a template of `cppParams` for a generic one), with the
member functions `Cpp.providerNames` lists, taking and returning the
arguments and results in the types of their widths as `struct externs`
does (`uint64_t` for every method of the library's of fixed widths, which
have at most 64 bits), and a `show()` that prints what `format` prints;
`#guard`s on the
specification (`Test/Externs.lean`); and an example that uses it,
registered in `SIMS` and `SIM_STIMULI` of `BUILD`, whose `sim-*` targets
compare `tuna run --plain --flatten` with the simulator and `rtl-*`
targets `tuna run --plain --rtl --flatten` with the module simulated, as
`dma` and `clockDomains` do for the library's first three and `bramTest`
and `bram` for `bram`.

**Tests.** `Test/Externs.lean` checks each method of each specification
(the counter, the xorshift32 sequence and seeding, the controller's
latency, its responses in order, every refusal and the format), each on
clocks of other names too (a `tick` on `a` ignores the ticks of `b`, the
controller's latency counts the ticks of its own clock), the controller
in the cycle semantics (a read and a write of one cycle in method order
and out of it, a value call after an action call, readiness on the state
the cycle started in), binding on any one clock and not on two, the
oracle's specification on an instance's clock, `tuna externs`, whose
declarations elaborate to the library's interfaces, what `tuna check`
says of externs the library does not cover, the C++ that binds the
providers, each ticked by its instance's clock, and that a reset reaches
the library's externs of its own clock only: in `clockDomains`, `rstSlow`
leaves `ft` and `rng`, on `fast`, as they are, through `Design.reset` and
through a tick of `slow` that asserts it, and resets `mem` and `st`;
`rstFast` the other way round, as an event; and the simulator's commit
and `async_reset`, and the instances' `rst` and `arst`, say the same. The
`dma` example (`Tuna.Examples`, `examples/dma.tuna`) is a reader and a
writer over `ddr`, with `tick` and `random`, all on the clock `sys`: its
rules meet a full read queue, a full write queue, a `deq` with no
response and the response path. The `clockDomains` example has the
library's externs on two clocks, `ddr` and a `tick` on `slow` and a
`tick` and `random` on `fast`, with value calls across the clocks, a
synchronous reset on `slow` and an asynchronous one on `fast`.
`sim-dma-trace` and `sim-clockDomains-trace` (80 cycles), `sim-dma-stim`
(`stimuli/dma.stim`, 72 cycles with `rst` asserted at the 40th) and
`sim-clockDomains-stim` (`stimuli/clockDomains.stim`, 66 ticks of the two
clocks interleaved unevenly, `rstSlow` asserted at the 14th and the 22nd
tick of `slow`, `rstFast` twice as an event and once at a tick of `fast`)
compare the providers with the specifications, and `cli-extern-errors`
runs `tuna check` on a file with an unknown extern, one whose interface
differs, one whose methods are on two clocks, and a `tick` on a clock not
called `clk`, which is bound. For `bram` (`bramSpec`), a write then a read,
the read seen a cycle later, a read and a write of one address in one
cycle (read-first), a word never written, the output register holding
without a read, a ROM booted from an image, a reset and a tick that change
nothing, the format and its digest (that of a memory of the same words),
the shapes `fit` takes and refuses, the parameters of an instance on any
clock, what `tuna check` says of a write of the wrong width, of an
interface of no shape of `bram`'s and of arguments it does not take, the
elaborator's errors for an image that does not fit, and a value call
after an earlier rule's `read_req` aborting; `Test/Cpp.lean`'s
`bramTest`, its cycles, the C++ that binds the provider template and the
SystemVerilog instances with their widths and image file; and
`Test/VerilogExterns.lean` the module's ports at its parameters'
defaults and the instances of a RAM and a ROM.

## A larger example: the CPU

`examples/cpu.tuna` is the pipelined CPU of the Kôika prototype
(`examples/cpu.lean` there, `mkCpu`, and `docs/cpu-pipeline.md`), written
in the concrete syntax as directly as it goes: the same registers, the
same five rules with the same bodies and ports, the same schedule, the
prototype's `match`es as `match`es. It is a design file
only, with no example of `Tuna.Examples` behind it, and boots
`fixtures/cpu.mif`, the prototype's image, a copy of its file.

**The ISA.** An 8-bit accumulator machine, 6502-flavoured and regular:
`a`, `x`, `y`, a stack pointer `sp` into page `$01`, the flags Z, C, N
and V, a 16-bit `pc`. An instruction is one word of a 32-bit ROM,
`opcode(8) ++ operand(16) ++ mode(4) ++ 0(4)`; the opcode's high nibble is
a group (loads, stores, ALU, compares, shifts, memory inc/dec, index
inc/dec, transfers, branches, jumps, stack, flags, NOP/HLT) and its low
nibble the member, 48 operations; the mode is one of 9 (implied,
accumulator, immediate, absolute, absolute,X, absolute,Y, indirect,
(zp,X), (zp),Y). Data is 512 bytes indexed by an address's low 9 bits;
`$FFFF` is an output port and `$FFFE` an input port that reads a fixed
`0x2a`. The demo (29 words) stores 10, 20, …, 60 at `$40`, points `$10`
at them, calls a subroutine that sums them through `(zp),Y` in a loop of
`ADC`, `INY`, `CPY #6`, `BNE`, adds the input port and returns, then
stores the sum to `$FFFF` and halts: 49 instructions, 7 of them
redirecting `pc`.

**The pipeline.** Both memories are the library's `bram` (*Externs*):
`imem`, 256 words of 32 bits without `write`, booted from the image, and
`dmem`, 512 bytes. `fetch_req` (IF1) asks `imem` for the word at
`pc[7:0]` and advances `pc` on port 1; `fetch_resp` (IF2) takes the word a
cycle later; `decode` slices it and computes where a load writes back;
`agen` drops an instruction of the other epoch, and otherwise computes the
effective address and the first memory access and hands the instruction
to the memory stage, when it is free; `mem_and_execute` runs the access
plan, one access a cycle, then executes and retires. Between the first
four are three one-element FIFOs (`if1_if2`, 17 bits, `if2_de`, 49,
`de_ag`, 48), of the bundles `fetched` (a pc and its epoch), `decodedRaw`
(the word fetched too, itself a bundle, `word`, of the instruction's
fields) and `decoded` (the fields, and where a load writes back), which the
stages build with constructors and read by field; they are the three
instances of one named module, `fifo(t)` at the three bundles, each written
out by `tuna print` as `fifoPipe`'s FIFO is, `first` and `deq` on port 0 and `enq` on port 1, as the
prototype's `mkFIFO`. The schedule is `[mem_and_execute; agen; decode;
fetch_resp; fetch_req]`, back to front, so each stage frees its FIFO
before the stage behind fills it, and it satisfies `bram`'s port
discipline as written: `fetch_resp` reads `imem.read_resp` before
`fetch_req` calls `read_req`, and `mem_and_execute`, first, reads
`dmem.read_resp` in one branch and calls `read_req` or `write` in others.
A taken branch, `JMP`, `JSR` or `RTS` writes `pc` and flips `epoch` on
port 0, which `fetch_req` and `agen` read on port 1 in the same cycle.

The memory stage's state is `mem_pending`, the next access, and
`mem_pendingResp`, set when a read was issued and its byte is due in the
next cycle: 0 none (execute), 1 the operand (or the input port, at once),
3 then 2 the low and high bytes of an indirect address (`+ y` for
`(zp),Y`, then 1 if the operation reads its operand), 5 then 4 `RTS`'s
two bytes off the stack, 6 `PLA`'s byte, 7 then 8 `JSR`'s two writes of
`pc + 1`; the file's comment and the prototype's docstring have the table.
A read takes two cycles (issue, consume), a write one.

**Its run.** `tuna check` says it is well formed with one lint, that
`in_port` is never written, which is what it is: the input port's fixed
pin, as in the prototype. `tuna run --plain examples/cpu.tuna 150`: `HLT`
retires in cycle 117 (`halted` is 1 after its commit and every rule
aborts from cycle 118 on), and the final state is the prototype test's
(`Tests/Cli/Suites/Cpu.lean` there, which runs 150 cycles and says it
retires in about 118): `a = 0xfc` and `out_port = 0xfc` (210 + `0x2a`),
`x = 0`, `y = 6`, `sp = 0xff`, `halted = 1`. The `cli-cpu` test checks
those lines and the cycle.

**Compared and synthesized.** A row of `SIM_FILES` with 150 cycles gives
it the targets of every simulated design: `sim-cpu-trace` (the C++
simulator against `tuna --flatten run --plain`), `rtl-cpu-trace`
(Verilator's model against `--rtl`) and `synth-cpu`, and every one agrees
byte for byte over the 150 cycles, through the halt. No stimulus: the CPU
has no inputs. Each target takes under 2 s, the RTL model's build about
2.5 s. `synth-cpu-ice40` checks that the memories are block RAMs on an
iCE40: `3 SB_RAM40_4K` (two for the ROM's 8192 bits, one for the RAM),
`146 SB_CARRY, 23 SB_DFF, 47 SB_DFFE, 164 SB_DFFESR, 8 SB_DFFESS, 744
SB_LUT4`, 1137 cells and 242 flip-flops (of the registers' 266 bits) in
about 1.4 s. The design has two value methods, `halted`, as the
prototype's `halted_out`, and `out_port`, the output port, so that
synthesis keeps the datapath that computes it and not only what decides
the halt.

**Deviations from the prototype**, each for the language: a `match` whose
default is `skip` has none; the extra value method `out_port`. The prototype's `when`
guards, `!=`, `>=`, `&&` and `||` are written as they are there (`>=u` for
`>=`), grouped as the prototype's terms are (a disjunction of four as two
of two); the FIFO's `first` and `deq` have guards too. The opcode groups,
the addressing modes and the two ports are named constants (`LOAD`,
`IMM`, `OUT_PORT`, …), a literal has no width wherever its position
gives one (`pc.wr1(pcv + 1)`, `reg a : bits 8 @clk = 0`), and the
payloads are bundles where the prototype slices bits by hand.

**Not ported:** the prototype's assembler and MIF writer (the image is
its committed output), its ISA `#guard`s, and its coverage and hazard
programs.

**What remains verbose.** The file prints to the design it printed to
before the sugar, byte for byte, so it keeps the core's shape where the
sugar would change it, and some of what is long is the language's:

- Each stage binds the fields it uses to variables, `let opg = di.opg in`,
  as the prototype does; using `di.opg` where it is needed would be
  shorter, and a design of fewer `let`s, the same in behaviour but not in
  print.
- The flags of a result, `fz.wr0(r == 0); fn.wr0(slice[7,1](r))`, are
  written out a dozen times, and the arms of the index and transfer
  operations repeat each other: that needs functions of the concrete
  syntax (an action with parameters, inlined where it is called), which
  are sugar but a larger front end than this.
- A bit is `slice[7,1](r)`; `r[7]` is `sel`, a dynamic index whose result
  is bool, another operation. A static bit select would be sugar for the
  slice.
- `0x00#8 ++ xv` widens as the prototype does; `zext[16](xv)` is shorter,
  and another operation of the core.
- A named module's parameters are types only. A width parameter, `module
  regfile(n)` with `bits n` and `slice[0,n]`, would be widths as
  expressions over parameters, which the parser could substitute as it
  substitutes constants; no design here needs it yet.
- A functional update, `e with { f = v }`, the constructor of `e`'s other
  fields and `v`, is not there: it needs the type of `e`, so the
  elaborator's, and its other fields read `e` once each, which wants `e`
  bound once (a `let` the core would show).
- A `let`'s value takes no width from its uses (`let x = 1 in` is an
  error): that is inference beyond the bidirectional checking the
  elaborator does.

None of these needs a change to the IR.

## The eGPU

`examples/egpu/egpu.tuna` is the eGPU, the soft SIMT processor of
Langhammer et al. (*A Statically and Dynamically Scalable Soft GPGPU*,
FPGA 2024), as the instruction set reference of its toolchain specifies
it (`docs/isa.md` there, which also decides what the papers leave open:
opcode numbers, the thread space's rounding, the predicate stack's
combination, the `branch` extension). The toolchain is not in this
repository; its assembler and its reference emulator produced the
fixtures the example is checked against. The design is the integer core
with predicates and the `branch` extension, a design file only, written
with the language as it is (no construct was added for it), and scaled to
8 scalar processors.

**The machine.** 16 lanes; up to 512 threads in wavefronts of 16, thread
*t* on lane *t* mod 16 of wavefront *t* div 16; 32 registers of 32 bits a
thread; a shared memory of 4096 words in four banks, lane *l* loading
through bank *l* mod 4 and a store writing all four; a predicate stack of
8 levels a thread, a thread active when every level is 1; a sequencer with
a 16-deep call stack, an 8-deep loop stack and the ANY flag. An
instruction is a 43-bit word, `ts(4) ++ op(6) ++ ty(2) ++ rd(5) ++ ra(5)
++ rb(5) ++ imm(16)`, the TS field choosing its thread space: all lanes,
the first four or lane 0, and all wavefronts, half, a quarter or the
first. The instructions: ADD, SUB, NEG, ABS, MAX, MIN, the 16- and 24-bit
multiplies (low and high), AND, OR, XOR, NOT, CNOT, BVS (bit reverse),
POP (population count), SHL, SHR (logical or arithmetic by the type,
amounts of 32 and more as the reference says), LOD and STO (effective
address `(Ra + imm) mod 2^16`, the bank address its low 12 bits), LOD #imm
(sign- or zero-extended, or the upper half, by the type), TDX and TDY
(the thread's coordinates in a `dim_x` × `dim_y` space, `dim_x` a power of
two), IF.cc, ELSE, ENDIF and WHILE.cc (the six conditions, signed or
unsigned by the type; IF pushes for every thread of the thread space,
active or not), JMP, JSR, RTS, INIT, LOOP, STOP, JANY and JNONE, NOP. Not
implemented, their instructions taking their slots and doing nothing:
FP32 arithmetic (the DSP block's floating point), the dot-product and SFU
units, the complex multiply, the virtual-bank store, the 32-bit
multiplier.

**Eight SPs for sixteen lanes.** The design has 8 scalar processors, a
named module `sp` instantiated as `sp0` … `sp7`, and issues a wavefront
as two *slots*: SP *s* serves lane *s* in the first (half 0) and lane
*s* + 8 in the second (half 1). So the architecture is the reference's,
every program runs unchanged and the emulator stays the oracle, with half
the ALUs. A slot is one wavefront, or half of one, of one instruction: an
operation or a predicate instruction takes two slots a wavefront for the
full width and one for `.w4` and `.w1`, a load four (four lanes a slot,
one through each bank, which is the reference's four read ports), a store
one a lane (its one write port), NOP one a wavefront, and a sequencer
instruction one slot, plus one to fetch the target of a taken branch
(`fetching`; the emulator's `--branch-penalty 1`). The slot's phase `ph`
says which lanes: the half for operations, the half and the quarter for a
load, the lane for a store.

An SP holds its two lanes' registers as two `bram`s of 2048 words, `rfa`
and `rfb`, one per operand and written alike (a block RAM has one read
port), at `reg ++ wavefront ++ half`; the predicate state of its 64
threads in a `Mem` of 12 bits (the stack and its depth), read and written
in the same cycle so that an `IF.t0` and the `ENDIF.t0` after it, each
one slot, see each other; two operand registers and, beside them, the
slot's control as the SP decoded it; the ALU in three stages, a register
of candidates between each two; and the result register. The top module
holds the sequencer and the four banks.

**The pipeline, and what shaped it.** Four rules, from the back of the
pipeline to the front as the CPU's are: `load`, `exec`, `issue` and `wb`.
`issue` runs the sequencer and, for a slot of a thread-space instruction,
asks every SP to read its operands (`sp.issue`: the two `read_req`s), and
hands the slot's control to `exec` through `s1`, `s2` and `s3`, the
slots issued one, two and three cycles before. `exec` registers the
register files' outputs in every SP (`opa` and `opb`, the operands of the
slot issued in the cycle before) and, with them, that slot's control as
the SP decodes it (`c1`: whether the SP takes part, the operation and its
flags, the register, the thread, the immediate and the value of LOD #imm,
TDX and TDY), so that nothing the ALU needs comes from the sequencer's
registers, whose fanout to the eight SPs was a third of the critical
path. It then executes the slot issued two cycles before: it reads each
SP's predicate state (`sp.pred`, once; the SP addresses its stack by its
own copy of the thread), and calls `sp.exec`, the ALU's first stage:
from the operand registers it compares, updates the predicate state,
computes the effective address, the result of every operation but the
multiplies, and the multiplies as five unsigned
products that fit one multiplier block each with nothing before or after
them on the path (the 16 × 16 one and the four 12 × 12 of the 24-bit
one, from the operands' halves), with the corrections that make them
signed when the type is (for a signed *x* = *xu* − 2^*n*·*xs*, *x*·*y* =
*xu*·*yu* − 2^*n*·(*xs*·*yu* + *ys*·*xu*) modulo 2^2*n*, the parenthesis
being the correction), and writes them with the slot's register and
thread, the address, the second operand and whether the thread is active
into `e2`. The same call is the second stage for the slot issued three
cycles before, summing the 24-bit product from its four blocks into `e3`,
while `load` requests the bank reads of a load's four lanes from the
addresses the SPs registered (`sp.lea`) and `exec` selects a store's lane
from what its SP registered (`sp.st`, a `match` on the lane, the
reference's "highest thread wins" falling out of the order) into `stq`;
and the third for the one issued four cycles before: the corrections
subtracted from the products' high halves, the result selected, a
product's low or high half or the first stage's, or a load's data taken
(the bank's output, passed in), and written into `s4`, while `exec`
writes the lane in `stq` to the four banks. `wb`, the same cycle, writes
`s4` into both register files (`sp.writeback`, reading `s4` through port
1). The ANY flag is set by `exec` a cycle after each slot of
IF, WHILE and ELSE executes its first stage, from the SPs' `act`
registers, over the instruction's slots. The comparison stays in the
first stage with the predicate update because the ISA has no predicate
hazard: an `IF.t0` and the `ADD.t0` after it, each one slot, are executed
in consecutive cycles, and the second must see the first's push, which it
does since the stack is read and written in the same cycle. Two rules of
the semantics decided this shape. An extern's methods take effect in their
order, a value read before any action and `read_req` before `write`, so
the rule reading a register file's output (`exec`) is scheduled before
the one requesting the next read (`issue`), and that before the one
writing (`wb`); and a rule makes one action call on an instance (α), so
the read request and the write cannot share a rule, which is why `wb` is
a rule of its own and why the result crosses from `exec` to `wb` through
a register written and read in one cycle (`s4`). The banks are the same
case the other way round: once a load's request and a store's write were
a slot apart in the pipeline they could fall in one cycle, and in one
rule the second call on a bank fails the rule (the trace said so, `failed
exec (a second action call on bank0)`, and the pipeline then stood
still), so the requests are a rule of their own, `load`, scheduled before
`exec` since a request precedes a write, and the banks' outputs, which
must be read before any request, cross from `load` to `exec` through a
register written and read in one cycle too (`ldq`). The stage registers
are read by rules scheduled before the rules that write them, as a Kôika
pipeline's are.

**Timing, and why the emulator's programs run.** A slot issued in cycle
*k* reads the register file in *k*, has its operands registered in
*k* + 1, executes in *k* + 2, *k* + 3 and *k* + 4 (the three stages) and
writes back in *k* + 4, visible to a read request in *k* + 5; a load's
bank read is requested in *k* + 3 and its word taken in *k* + 4; a
store's lane is selected in *k* + 3 and its word written in *k* + 4,
visible to a load's request in *k* + 5; a predicate update is visible to the next
slot's execution; the ANY flag to the sequencer three cycles after the
last slot. All writes land in the order of their slots. The reference has
no interlocks: a program is correct when it is hazard-free under the
toolchain's model, which is per wavefront: a result is ready 9 cycles
after the operation issued that wavefront (17 for a load), a consumer
reads a wavefront when it issues it, a load's lane reads 4 cycles after
the store's lane wrote, and a JANY reads the flag 12 cycles after the
predicate instruction's last wavefront. Such a program runs here as the
emulator runs it. Every instruction takes here at least the slots it
takes there, wavefront by wavefront (two a wavefront for a full-width
operation, the same for the others), so the issue of a consumer's
wavefront is at least as many slots after the issue of the producer's
last slot for it as the model's gap, which is at least the latency; and
the result is visible 5 slots after that slot, within the 9 or 17 (the
register between a register file and the ALU and the ALU's third stage
spent one each; there is room for four more). A store's word is written
4 slots after its slot and a load's request made 3 after its, so a load
slot two or more after a store's sees it, within the model's 4; the flag
is read 3 slots after the predicate's last slot, within the 12. The fixtures are generated with hazards as
errors, so a program that is not hazard-free is refused. The design
counts its cycles (`cycles`), and the fixtures predict them from the
executed instructions by the slot model above; the design's count is
checked against the prediction on every program.

**The host.** `host_imem` writes an instruction word, `host_mem` a data
word to all four banks, `host_start` sets the number of wavefronts and
log2 of `dim_x` and starts the core at 0; `halted`, `cycles` and `pc` are
outputs, and `host_addr` with `host_data` read the shared memory back a
word a cycle, when the core does not run. A program's stimulus
(`examples/egpu/programs/<name>.stim`) is its loading and its start, one
tick each; `examples/egpu/check.sh` appends the ticks of the run and a
request for each of the 4096 words, runs an engine and compares the
tick's outputs, the SHA-256 of the words read back and, where the engine
shows them (the cycle semantics and the C++ simulator; the RTL harness
sees no further than a block RAM's ports), the FNV-1a digests of the
instruction memory, the banks and the sixteen register files with the
emulator's final state, which `examples/egpu/fixtures.py` wrote with the
toolchain's emulator, configured as the design is (the features `base`,
`pred` and `branch`, 4096 words, 8 levels, a one-cycle branch penalty).

**The programs.** `mini` (a thread-space operation, an immediate, a store)
and `smoke` (every implemented instruction, the three widths, the
predicates, both loops, a subroutine, 32 threads), written for this
design, and eight of the toolchain's examples that the integer core
covers, unchanged: `gcd`, `isqrt`, `prefix_sum`, `fir_q15`, `cordic`,
`hamming_knn`, `floyd_warshall` and `collatz`. Each is checked on the C++
simulator and on the Verilator model (`egpu-<name>-sim`,
`egpu-<name>-rtl`); `mini` is also run by the cycle semantics against
both, tick by tick (`egpu-mini-trace`), which takes a tenth of a second a
tick on this design, the digests of the sixteen register files in every
tick's trace, so the others are not. The final states agree on every
program, and the cycles are the model's:

| Program | Threads | Instructions executed | Emulator cycles | Design cycles |
| --- | --- | --- | --- | --- |
| mini | 32 | 19 | 53 | 60 |
| smoke | 32 | 359 | 1133 | 1275 |
| gcd | 512 | 350 | 6275 | 11588 |
| isqrt | 512 | 185 | 5457 | 10226 |
| prefix_sum | 512 | 30 | 6209 | 6530 |
| fir_q15 | 512 | 141 | 7521 | 10402 |
| cordic | 512 | 365 | 13761 | 23234 |
| hamming_knn | 512 | 1690 | 25073 | 39570 |
| floyd_warshall | 256 | 431 | 7145 | 7738 |
| collatz | 512 | 3155 | 48355 | 94340 |

The design takes about twice the emulator's cycles on programs of
full-width operations (the two slots a wavefront) and about the same on
those dominated by loads and stores (`prefix_sum`, `floyd_warshall`),
whose slots are the reference's.

**Place and route.** `pnr-egpu-ecp5` (built on request) emits the design
with its library modules, synthesizes it with Yosys for a Lattice ECP5
and places and routes it with nextpnr for the 85K part, a report of cells
and frequency. With seed 1, over the shapes the design has had, each a
commit: the ALU fed from the register files' outputs in one cycle; the
operand registers added; the ALU in two stages; the control decoded and
registered in each SP; the ALU in three stages with the products one
block each; and the memory paths pipelined (the load's request and the
store's lane a stage after the address, the store's write one more):

| | ALU from the RAMs | operand registers | ALU in two stages | control in each SP | ALU in three stages | memory paths |
| --- | --- | --- | --- | --- | --- | --- |
| LUT4 | 19523 | 21655 | 20399 | 19753 | 20079 | 19321 |
| CCU2C (carry chains) | 930 | 930 | 1039 | 1037 | 1183 | 1181 |
| flip-flops | 1119 | 1677 | 2321 | 2373 | 4316 | 4725 |
| DP16KD (block RAMs) | 99 of 208 | 99 of 208 | 99 of 208 | 99 of 208 | 99 of 208 | 99 of 208 |
| MULT18X18D | 48 | 48 | 72 | 72 | 40 | 40 |
| max frequency | 30.2 MHz | 34.8 MHz | 42.3 MHz | 48.2 MHz | 50.1 MHz | 59.8 MHz |
| critical path, logic | 15.4 ns | 10.5 ns | 7.9 ns | 8.4 ns | 3.8 ns | 3.2 ns |
| critical path, routing | 17.8 ns | 18.3 ns | 15.7 ns | 12.4 ns | 16.2 ns | 13.5 ns |

The block RAMs are the register files (2 × 8 × 4), the banks (4 × 8) and
the instruction memory (3); the multipliers, since the split, one block
for each of an SP's five unsigned products. Yosys takes a product of
zero-extended operands at the operands' width but not one of
sign-extended operands: the signed products as first written took six
blocks an SP with their combining adders on the path, and nine once
registered. In the first shape the critical path ran from a register
file's output (a block RAM's clock-to-output is 5.8 ns on this part)
through the ALU and the result multiplexer into the result register. The
operand registers took the RAM off it, at one slot of latency, which the
model has room for (above); the path was then from the control stage
through the predicate lookup and the ALU into the result register, the
48-bit product, the two barrel shifters and the operation's multiplexer
in one cycle. The second stage took the product's selection and the
shifts by constants out of that cycle, at no latency; the path was then
from the control stage register through the type's signedness, which
selected the extension of the multiplier's operands in every SP, into a
multiplier, its combining adders and the candidates register, 7 of its
15.7 ns of routing the control's fanout to the eight SPs. The control
copies in the SPs took that fanout off: 8.4 ns of logic and 12.4 of
routing, the operand select, the multiplier and its adders. The third
stage with the single-block products took the multiplier off, at one
slot: 3.8 ns of logic and 16.2 of routing, from the sequencer's control
stage through the store's selection of its lane's SP, the predicate state
read from that SP's stack and the four bank writes, a path from the top
module's registers out to every SP and back to the banks, nearly all of
it wire. The memory stages took the stack and the selection off it: the
path is now from an SP's registered load address through the quarter's
select and the port's multiplexer with the host's request into a bank's
address register, 3.2 ns of logic and 13.5 of wire from one corner of
the part to the other; the sequencer's loop stack (`lsp`, its read, the
17-bit decrement and the compare) is close behind. What is left is
placement, not logic: the eight SPs and the four banks are spread over
the part, and every path from one to the other is wire. The flip-flops
are the registers added at each step (the operands, the control copies,
the candidates of two stages, the memory stages); the LUT4
count moved a few percent with Yosys's mapping each time. The IR passes
change nothing in this design's hardware: the netlist compiled with
`--no-opt` differs by three wires, the dynamic conflict checks of
`host_imem` and `host_start` that the certificate drops, and the two
place and route in 2% of each other.

**What the port found.** The language carried the design without
additions: bundles for the word, the slot's control and the SP's
messages, `match` on the opcode, the named module for the SP, `const`s
for the opcodes. What it cost: the eight SP instances are called by
name at every call site (eight lines for each of `issue`, `exec` and
`writeback`, and a `match` of eight arms to select a store's lane), the
16-fold form of which a construct over instance arrays would fold; the
three-rule shape above is forced rather than chosen; and a design of 79
instances runs at a tenth of a second a tick in the cycle semantics,
almost all of it the digests of the block RAMs' 40K words printed in every
tick's trace.

## Theorems

`Tuna/Theorems.lean` is the index: every theorem below restated with its
hypotheses and proved by reference (`Tuna.Theorems.oraat`, …,
`compile_fired`). Nothing is left to prove: a theorem still to prove
would be stated there as a proposition with what it waits for. `Test/Theorems.lean` checks that the theorems use no
axioms but `propext`, `Classical.choice` and `Quot.sound`.

1. **ORAAT** (Kôika Theorem 1 with its Lemma 1), proved for flat designs
   in `Tuna/Proofs/Oraat.lean` (`Design.oraat_externs`, and `Design.oraat`
   without externs) and for every design, whatever its nesting, in
   `Tuna/Proofs/OraatTree.lean` (`Design.oraat_tree_externs`, and
   `Design.oraat_tree` without externs). A flat design's top module is a
   node over leaves (`Module.flatExt`, `Module.isFlatLeaf`): registers,
   memories, externs, and nodes with neither children nor rules, such as a
   flattening's tokens, whose methods only compute (`Module.flat` and
   `Module.isPlainLeaf` without externs). It is `Module.IsFlat` without
   rules below the top (`Module.flatExt_of_isFlat`): the kernel fires a
   childless node's rule `r` as `q.r`, which the rule names of the flat
   theorem's hypothesis do not keep apart from a top rule named `q.r` (the
   `shadow` test). For such a design that is well formed, whose rules have
   distinct names, whose externs are call-driven under the oracle (below;
   nothing without externs), and a tick of a declared clock `c` in which
   every asserted reset is a reset of `c`, in either mode, from every state
   and with every environment:
   `D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick ...).1`.
   `tickSteps` is read off the tick, item by item of the top module's
   schedule (`Body.itemSteps`): `fire` for every rule that fired while the
   item ran (a rule item's, or a sub-module's wherever an `inst` item runs
   its schedule, named with its path), `action` for an input the
   environment drove successfully, a read with its result for an output
   read successfully; then `reset` for every asserted reset. `Replays` says
   the kernel runs the events in order to the state the tick commits,
   every read returning in the kernel what it returned in the tick, in the
   state the events before it reach. Corollaries: `oraat_run` (`D.run` of
   `tickEvents`), `oraat_value`, each also with externs
   (`oraat_externs_run`, `oraat_externs_value`) and for trees
   (`oraat_tree_run`, …), and `tickSteps_fired`/`_value`/`_action` (the
   steps are the rules, outputs and inputs the tick reports, for every flat
   design and every oracle; `tickSteps_fired_tree`, …, for every design).
   The hypotheses are what is true: well-formedness makes the rules and
   inputs of `c`'s schedule write only registers and memories on `c`, the
   ones `c`'s commit changes; the tick resets registers and externs of
   `c` only, the kernel's `reset` every register with that reset and every
   extern of the clocks it is declared on; kernel events name rules.
   `Design.oraat_of` states the flat theorem under exactly the
   consequences of well-formedness it uses (`Module.FlatOK`: flat, with
   call-driven externs; `Module.ActsOnClock`: the rules and inputs of
   `c`'s schedule act on `c`; `Module.ResetsDeclared`: a register's reset
   is declared on its clock).

   Externs. The cycle semantics has the conflict rules that make the two
   semantics agree on them (an extern's ports, in Semantics 2): a value
   call succeeds only if no earlier rule of the cycle made an action call
   on the extern, so the state the tick reads, the beginning-of-cycle one,
   is the one the kernel reads, the one the earlier rules left
   (`ExternLog.apply_of_none`); and a cycle's action calls are made in
   method order, the order the commit applies them in, so a call applied
   last by the commit is the kernel's last (`ExternLog.foldl_applyStep_last`).
   The commit then applies the oracle's `reset` of the asserted resets of
   `c` to every extern with a method on `c`, in declaration order, after
   its calls; since every asserted reset is of `c`, these are all the
   asserted resets (`Module.sampledResets_eq`), the kernel's reset steps,
   which come after the rules, and they reach the same externs in the
   kernel: an asserted reset is declared on `c` and no other clock, so it
   reaches an extern there exactly when one of the extern's methods is on
   `c` (`Module.resetClocks_any`). So an extern's resets may do anything.
   What the oracle must
   add is `Oracle.CallDrivenOn` (`Denot.CallDriven` for each of the
   design's externs): `tick c` is the identity, since a kernel run has no
   cycles; and ordered readiness, a call of action method `m` that the
   extern accepts on a state it still accepts after a successful call of
   a method `m' < m` on that state, since a tick checks readiness on the
   beginning-of-cycle state and `ExternLog.apply` skips a call that fails
   at the commit, while the kernel makes the call on the state the earlier
   rules left and aborts the rule if it fails. Chained along the earlier
   calls of the cycle, all of earlier methods, it makes the kernel accept
   every call the tick accepts, so the commit skips none
   (`ExternLog.foldl_applyStep_ready`, `ExternLog.action_apply_markWrite`).

   For trees, in `Mode.fjfj`, the flat theorem is applied to the design's
   flattening and carried back along theorem 2. The flattening of every
   design is flat (`Module.flatten_flatExt`: its children are the tree's
   registers, memories and externs and its sub-modules' tokens), and its
   externs are the tree's, call-driven when the tree's are
   (`Module.flatten_flatOK`); it satisfies `oraat_of`'s hypotheses when the
   design is well formed, without its own well-formedness being proved (an
   inlined body acts on the clock its source acts on: a token's methods
   are on the clocks of the methods they stand for, an inlined value
   method makes no action call; the registers are the tree's; the rules
   are the tree's, named with their paths, so the hypothesis is
   `D.ruleNames.Nodup`, the names the kernel fires by). A tick of the
   flattening stands for the same steps as the tree's
   (`Module.flatten_tickSteps`: both runs are related item by item); the
   kernel of the flattening replays them, so does the tree's kernel
   (`Design.Replays.of_flatten`), to a state whose flattening is the
   flattened tick's, hence the tree's tick's (`flatState` is injective).
   The tree theorem with externs also asks that the design's externs have
   no rules of their own, as `Design.flatten_fire` does: the flattening
   lists them after the design's.
2. **Flatten** (proved, `Tuna/Proofs/Flatten.lean`), in `Mode.fjfj`:
   - `Design.flatten_tick`: a tick of `D.flatten` from `D.flatState s`
     ends in the flattened state and log of `D`'s tick from `s`, fires and
     fails the same rules, in order, and gives the environment the same
     results, failures told apart only up to their reasons
     (`TickOut.forget`);
   - `Design.flatten_denot`: in the kernel, `D.flatten` starts in the
     flattened initial state, has the same rules by name and in order, and
     firing a rule, calling a method and resetting commute with
     `Design.flatState`, success and failure agreeing (`Agree`); the
     design's own externs are assumed to have no rules of their own under
     the oracle, which would otherwise come last in the flattening, so
     nothing is assumed of a design without externs.
   - `Module.flatten_toFlat?` and `Design.flatten_compile`: a node's
     flattening converts to a flat module (`Module.toFlat?`), its
     children, the tree's registers, memories and externs and the tokens
     of its former sub-modules, being leaves (`Module.toLeaf?`), so a
     design whose top module is a node compiles after flattening; a top
     register, memory or extern is not a node and never compiles. With
     `Module.applyTop_toFlat?` and `Design.applyTop_compile`
     (`Tuna/Proofs/Flat.lean`), an optimization of the top's body keeps
     the children, all that `toFlat?` looks at, so a flattened and
     optimized design compiles.

   Failures' reasons may differ (a second action call on a former child
   is one on its token; a failure in an inlined method is not wrapped in
   `inMethod`). In `Mode.strict` the theorems are false: an inlined body
   shares its caller's β, so two methods of one child that read one
   register fail in the flattening (the test shows `fifoPipe`'s
   `consume`). This is why β is enforced statically
   (well-formedness) rather than dynamically. The proof follows the
   definitions: one call of a leaf at its new place and of a token, the
   simulation of a node's code by its inlining (induction on the tree,
   then on the code), schedules, then the commit; see the modules'
   documentation.
3. **Compiler** (Kôika Theorem 2), proved in `Tuna/Proofs/Compile.lean`.
   For a design `D` with `D.compile = some C` (every flattened design
   compiles) and an oracle total on `D`'s externs (`Oracle.TotalOn O D`:
   their value methods never fail; implied by `Oracle.Total`, and true of
   every oracle when `D.externs = []`), every clock, environment, resets
   and state:
   - `Design.compile_step`: `C.step O c env resets R = (D.tick .fjfj O c
     env R resets).1`;
   - `Design.compile_outputs`: `C.outputs O c env resets R = (D.tick …).2
     .out.observe`;
   - `Design.compile_fired`: the rules of `C.fired` whose `fire` wire is
     `1` are `(D.tick …).2.fired.fired`, and the others the names of
     `fired.failed`, in schedule order.

   `D.compile` compiles under `Flags.optimized`: it leaves out the checks
   a certificate names (*Certificates* under *The compiler*), merges a
   port's writes one-hot and folds a rule's own write flag out of its
   checks; and the three are instances of the theorem under any flags
   whose certificate is sound, `Design.compileWith_step`,
   `Design.compileWith_outputs`, `Design.compileWith_fired`, for `f :
   Flags` with `f.cert.Sound` and `D.compileWith f = some C`, whatever
   `f.onehot` and `f.foldFire` say (the merge evaluates to `L ++ ℓ` or
   `L` either way, `HwLog.eval_mergeWith`, and `andFoldS` to what `andS`
   does, `Circuit.eval_andWith`). A sound certificate: after the
   items before a rule, a rule whose condition holds as the circuits
   read it (`Rule.GuardHolds`, over `Leaf.relaxed`: a port-1 read
   forwards the earlier port-0 write, every other read is the leaf on
   its state) finds nothing written at the leaves the certificate names,
   and nothing at all at those it writes, so the checks left out would
   have passed (`Tuna/Proofs/Certificate.lean`). `Certificate.dynamic_sound`
   is immediate and gives `Design.compilePlain_step` (and `_outputs`,
   `_fired`) for `Flags.plain`, Kôika's compiler as it was;
   `Certificate.static_sound` (`Tuna/Proofs/Certify.lean`) is the static
   conflict analysis: over a schedule's items, an independent earlier
   rule, or one of the environment's items independent of the rule
   (`Body.independent_step`, the same step for both), leaves the leaf
   read-only, and one exclusive by its guard does
   not fire, since its guard held as the circuits read it
   (`Action.evalPure_of_cycleEval`), the later rule's does too, the
   shared port-1 reads see the same port-0 writes (`Body.runItems_port0`,
   the side condition on port-0 writes between them), and two conditions
   `Action.disjoint` tells apart are never both `1` from the same reads
   (`Action.disjoint_evalPure`).

   Totality is needed because a circuit reads an extern's value method as
   a wire, which has a value whatever happens; whether an action call is
   accepted is a wire too (`leafReady`), so action methods may fail. The
   proof is Kôika's Appendix A over the aligned shapes: a hardware log
   evaluates to a semantic log (`Leaf.evalLog`, `HwLog.eval`, in the values
   of the previous stage's log; `empty`, `merge` and `mux` to `Log.empty`,
   `append` and the branch taken, and the one-hot `mergeGated` to the
   branch's `append` given that the data wires of the log before it are
   `0` where their flags are, `HwLog.DataZero`, which both merges keep),
   and `HwLog.wf` to `HwLog.Wf`, Figure 5 as a predicate on semantic logs.
   `compileAction_mono`: along a rule, `ok` only falls and flags only rise
   (`Rises`), so `Wf` only falls. `compileAction_correct`, by induction on
   the action with one leaf call at a time (`Leaf.callValue_correct`,
   `callAction_correct`, a childless node's body by `compileClosed_correct`):
   if the semantics succeeds from the evaluated log and α, the circuits
   evaluate to its value, log and α, with `ok` unchanged and `Wf` as it
   was; if it fails, `ok` is `0` or `Wf` fails at the end, so `fire = ok ∧
   wf` is exactly success. The scheduler item by item
   (`compileItem_correct`): an item is compiled over the log before it as
   it reads it, which in the values of the previous stage's log evaluates
   to the semantics' log (`HwLog.eval_named`), so the lemmas about rules
   hold of it as of any log, in those values. Then the commit leaf by leaf
   (`Leaf.step_correct`), in the values of the last stage's log, and the
   design's state cast along `Compiled.flat_eq`. The compiler's
   circuits are typed by the leaves' interfaces (a register's data has
   type `r.iface.actions[k].arg`, `r.ty` only after unfolding
   `Reg.iface`), which `simp` and `rw` do not see through; the per-leaf
   lemmas are stated at the semantics' types and proved with `show`.
4. **Refinement** (Fjfj §6), proved in `Tuna/Proofs/Refinement.lean`.
   `Denot.Refines impl spec` is `∃ φ, Denot.Simulation impl spec φ`: the
   initial states are related; related states return the same from every
   value method; every rule step of `impl` is matched by zero or more rule
   steps of `spec` (`Denot.Steps`, stuttering); every action method that
   succeeds in `impl` succeeds in `spec`, followed by rule steps of `spec`
   that re-establish `φ`; and a reset of both preserves `φ`. It is a
   preorder (`Refines.refl`, `Refines.trans`) and a congruence for
   bodies, `Body.denot_refines mode body subs₁ subs₂ : (∀ j, (subs₁
   j).Refines (subs₂ j)) → (body.denot mode subs₁).Refines (body.denot
   mode subs₂)` (Fjfj Theorem 6.2), in either mode, with the children's
   relations pointwise (`Body.denot_simulation`). The key lemma is
   `Body.eval_sim`: a rule or method body that succeeds over the
   implementations succeeds over the specifications with the same value
   and β, and with action results related up to the specifications' rule
   steps, which the body's specification takes after its own step as the
   children's lifted rules (`Body.commit_sim`). For module trees,
   `Module.denot_node_refines`, `denot_update_refines` and
   `denot_replace_refines` (replacing a child by a refining module);
   trace inclusion (Fjfj §6.3) is `Denot.Refines.behaviors`. The test
   proves Fjfj Theorem 6.1, `fifo1` refining a list queue written as a
   `Denot`, and instantiates the congruence on `fifoPipe`, with the
   specification as a denotation and as an extern.

   Relational specifications, proved in `Tuna/Proofs/Spec.lean`.
   `Spec.Refines sp₁ sp₂` is `∃ φ, Spec.Simulation sp₁ sp₂ φ`, the
   simulation of `Denot.Simulation` with relations: every initial state of
   `sp₁` related to one of `sp₂`, every result and every successor of
   `sp₁` one of `sp₂`'s up to `sp₂`'s steps, every reset matched. It is a
   preorder with trace inclusion (`Spec.Refines.behaviors`). `RefinesSpec
   impl spec` is `(Spec.ofDenot impl).Refines spec` (`refinesSpec_iff`
   unfolds it), and `Spec.ofDenot` is faithful: `RefinesSpec impl
   (Spec.ofDenot spec) ↔ impl.Refines spec`, `RefinesSpec d (Spec.ofDenot
   d)`, and `RefinesSpec.behaviors` is trace inclusion from some initial
   state of the specification. The congruence with relational children
   (Fjfj Theorem 6.2 with axiomatic children) is `Body.denotRel_refines :
   (∀ j, RefinesSpec (subs j) (specs j)) → RefinesSpec (body.denot mode
   subs) (body.denotRel mode specs)`, in either mode, the composite of
   `Body.denotRel_refines_denotRel` (specifications refining
   specifications, pointwise simulation, `Body.evalRel_sim` and
   `Body.commitRel_sim` as for denotations; initial states and resets
   chosen child by child) and the agreement over deterministic children:
   `Body.denot_refinesSpec_ofDenot` and its converse
   `Body.denotRel_ofDenot_refines`, both with equality as the simulation.
   `Module.denotRel_replace_refines` replaces a child of a tree by a
   specification it refines. The test gives specifications no `Denot`
   can write down (`anyByte_not_denot`, `anyQueue_not_denot`): an input
   stream that may give any byte, so that the pipeline under every oracle
   refines its body over that stream, and a queue of any capacity whose
   `canEnq` and `canDeq` may refuse at will, which `fifo1` refines through
   the list queue, so that `fifoPipe` refines its body over that queue; it
   also runs `produce` twice in the relational `fifoPipe` from a queue of
   capacity 2.

   A module with a rule of its own, in the spirit of Fjfj: `fifo2`, two
   `fifo1`s and a rule `move` that carries the head of the first into the
   second, refines the arbitrary queue, in either mode and under any
   oracle (`fifo2_refinesSpec`). The proof is the method end to end. By
   hand, two arbitrary queues in series are an arbitrary queue
   (`fifo2_body_refines`): the body's relational denotation over two
   `anyQueue`s refines `anyQueue`, the specification's list being the
   second queue's followed by the first's and its capacity the sum of
   theirs, which `move` preserves with no step of the specification, the
   only case of a simulation so far in which an implementation's rule
   does something. What a successful outcome of the relational semantics
   says happened, one lemma per form (`Body.evalRel_callValue_ok`,
   `Body.evalRel_callAction_ok`, `Body.evalRel_seq_ok`,
   `Body.runRuleRel_ok`, `Body.runValueRel_ok`, `Body.runActionRel_ok`),
   is what such a proof destructures, a method or a rule in a few lines. By the congruence, `fifo2` over any two modules that
   refine the arbitrary queue refines its body over two arbitrary queues
   (`fifo2_over_refinesSpec`), and by transitivity `fifo2` over `fifo1`s
   refines the arbitrary queue, as does `fifo2` over `fifo2`s, a
   four-element FIFO (`fifo4_refinesSpec`). The specification has to be
   relational: with an element in transit in `q1`, `fifo2` answers
   `canEnq` and `canDeq` false while a list queue of capacity 2 answers
   both true, so `fifo2` refines no list queue of any capacity
   (`fifo2_not_refines_queueSpec`). `fifoPipe2`, `fifoPipe` over `fifo2`
   with `move` scheduled between its rules so that all three fire every
   cycle, refines its body over the arbitrary queue as `fifoPipe` does
   (`fifoPipe2_refinesSpec`).

5. **Optimizations** (*Optimizations*), proved in `Tuna/Proofs/Equiv.lean`
   (within a cycle), `Tuna/Proofs/KernelEquiv.lean` (the kernel) and
   `Tuna/Proofs/Schedule.lean` (schedules), in `Mode.fjfj`:
   - `rewrite_equiv`: a local rewrite that is equivalent at every node
     (`Action.Equiv`, in a cycle and in the kernel) is equivalent applied
     everywhere by `Action.rewrite`, since both equivalences are
     congruences for every context of `Action`;
   - `opt_tick_node`: for a design whose top module is a node, replacing
     its parts by tick-equivalent ones (`Body.TickEquiv`) keeps every
     tick's state, log and results up to failures, at the same state type
     (`Design.ofTopParts`); `opt_tick` is the same for `Design.applyTop`
     of any design, the states related by `HEq`; `opt_fired` adds the rules
     reported, under `Body.SameFired`; `Design.runCycles_node` carries it
     over a run of cycle events; `opt_compile`: an optimized design
     compiles when the design did. These are what make the driver's
     default sound: every command that runs, compiles, simulates or checks
     a design takes it flattened and optimized unless `--no-opt` is given
     (*Conventions*);
   - `opt_denot`: an optimization of the schedule alone
     (`BodyOpt.ScheduleOnly`) keeps the kernel denotation, in both modes,
     and `oraat_opt` is ORAAT through it: every tick of the optimized
     design is replayed by the original's kernel;
   - `itemsCommute_of_disjoint`, `itemsCommute_of_exclusive`: two rules
     with disjoint footprints (`Rule.Disjoint`), or exclusive ones
     (`Body.Exclusive`), commute in a schedule (`Body.ItemsCommute`), by
     `Body.cycleEval_frame` and `Body.cycleEval_local` (a rule's run
     within a cycle reads and writes the logs of the instances it calls
     only) and `Body.foldl_swap_adjacent` (adjacent commuting items may be
     swapped under the schedule's fold);
   - the static conflict analysis, over leaf children
     (`Module.LeafChildren`, which the top of a flattened design has,
     `Module.flatChildren_leafChildren`), in `Tuna/Proofs/Reads.lean` and
     `Tuna/Proofs/Guard.lean`: `itemsCommute_of_independent`: two rules
     that share only instances both of them merely read
     (`Rule.Independent`) commute, since a read of a leaf returns what the
     state and the earlier rules' writes say and marks itself only;
     `exclusive_of_guards`: two rules guarded by conditions that read only
     and can never both hold (`Rule.ExclusiveGuards`, by `Action.guard?`,
     `Action.disjoint` and the structural equality `Action.beqHet`, whose
     soundness is `Action.beqHet_spec`) are exclusive; so conflict-free
     rules (`Rule.ConflictFree`, Bluespec's CF: independent or with
     exclusive guards) commute, `itemsCommute_of_conflictFree`;
   - the passes: `foldConsts_sound` (tick-equivalent, same rules, same
     kernel), `dropDeadRules_sound` (tick-equivalent, same rules fired,
     same kernel; the dropped rules' failures go unreported),
     `reorder_sound` (`Tuna/Proofs/Reorder.lean`: over leaf children,
     tick-equivalent and the same kernel; the rules reported in the new
     order), with `Opt.sortBy_foldl`, that a stable insertion which only
     passes commuting items keeps a schedule's log and results, and
     reports the same rules in another order; `reorder_fired`: the
     reordered schedule fires the same rules and fails the same rules,
     its lists a permutation of the original's (`Body.PermFired`,
     `Fired.Perm`, `Opt.reorder_permFired`,
     `Design.flatten_reorder_fired`), since two commuting items report
     the two rules in either order (`Body.ItemsCommute` says so); the
     failures by name, as a rule failing after one whose guard excludes
     its own may fail for another reason than before it.
6. **The emitter's netlist**, proved in `Tuna/Proofs/NetlistBuild.lean`,
   `Tuna/Proofs/NetlistRules.lean` and `Tuna/Proofs/NetlistWF.lean`: the
   netlist that the SystemVerilog emitter prints (`Verilog.build`,
   *SystemVerilog*) computes what the circuits do, so that what is left
   unverified is the printer's text and scaffolding. A node's value
   (`Node.value`, `Netlist.values`) is computed from the widths and values
   of the nodes before it: a gate folds its operands as the IR's operators
   do at the node's width (`fold`), a leaf read is `Circuit.eval`'s read
   truncated to the width, an input the environment's. A way of adding a
   node is sound (`MkSound`) when, from a well-formed netlist and a node
   whose operands are in it, it gives a well-formed netlist that extends
   it and the position of a node that has, on every state, environment
   and resets, the value the node would have had added as it is; `insert`
   (hash-consing) is, and so is `mkNode`, the peephole rules over it
   (`mkNode_sound`, from `simplify_sound`: constant folding, the Boolean
   identities, Kôika's §6.4 multiplexer rules, absorption, the halves of
   a concatenation, shifts by a constant), each proved for the node's
   width as well as its value (`Adder`, `mkNode_adder`), which the gates
   above it read. The conversion (`addCircuitWith_correct`) keeps an
   invariant (`Conv.Inv`): the netlist is well formed and every circuit
   recorded as converted in a context is computed by its node in the
   values of that context's `prev*` wires, which are, for stage `k` of a
   clock, the values of the log after stage `k - 1` (`ClockConv.vals_eq`,
   what `ClockCircuits.run` threads), so that a `prev*` wire of stage `k +
   1` is the node of stage `k`'s log wire; the clocks' contexts follow each
   other, and one assignment of values to contexts serves every clock
   (`ChainFrom.reads`). Each phase of `buildM` keeps it and gives roots
   that compute what they stand for (`buildM_correct`). Then, for a
   compiled design and a declared clock `c`, the netlist's tick of `c`
   (`Built.step`, `Built.outputs`, `Built.fired`, a register's reset
   peeled off and taken where asserted) is the circuits' (`build_step`,
   `build_outputs`, `build_fired`, for circuits compiled under any flags,
   `D.compileWith f`, the default's and `--no-opt`'s alike), under two
   conditions the emitter
   relies on: the externs' action ports of `c`'s tick are enabled only for
   methods on `c` (`Compiled.ExternsIdle`; the netlist drives a port from
   its method's clock's circuits only, where a tick's circuits present
   every port), and no other declared clock's schedule has a stage of a
   method that `c`'s has (`Compiled.MethodsApart`; the netlist has one
   port per method, converted from the first clock that calls it).
   Well-formedness gives both, on every oracle and under any flags
   (`Compiled.externsIdle_of_wf`, `Compiled.methodsApart_of_wf`, for
   `D.compileWith f = some C`; either merge keeps an unwritten write flag
   `0`, `SchedState.push_idle`): a
   compiled action leaves the write wire of a method it does not call as
   it was (`compileAction_wr`), and the rules, inputs and outputs of `c`'s
   schedule call action methods on `c` only (`Module.ActsOnClock`,
   `Module.MethodsOn`), so every write wire of a method on another clock
   stays `0` along the schedule (`compileItems_idle`); a method's stage
   comes from its item (`compileItems_stages`), which is in its clock's
   schedule only. With the compiler's theorems, for a well-formed design
   that compiles and an oracle total on its externs:
   `Design.netlist_step_wf`: `(build D C).step C O c env resets R =
   (D.tick .fjfj O c env R resets).1`; `Design.netlist_outputs_wf`: its
   `outputs` are `(D.tick …).2.out.observe`; and `Design.netlist_fired`,
   which needs no well-formedness: the rules whose `fire` node is `1` are
   `(D.tick …).2.fired.fired`, the others the names of `fired.failed`, in
   schedule order. `Test/Netlist.lean` evaluates the netlist against the
   circuits on every example, as they are and flattened.
   The printer writes each wire and each root as an expression tree
   (`Verilog.Expr`, `Tuna/Backend/Expr.lean`), proved in
   `Tuna/Proofs/NetlistExpr.lean` to mean the netlist: an expression's
   value (`Expr.eval`) reads a gate, a memory read, a register, an input
   and a reset as `Node.value` reads the node, and a name (`ref`) as its
   node's value; the unfolding of a node (`Expr.ofNode`) and the
   definition of a wire (`Expr.define`) have the node's width, for any
   fuel (`Expr.width_ofNode`, `Expr.width_define`), and in a well-formed
   netlist, given more fuel than the node's position, evaluate to the
   node's value whichever nodes have names (`Expr.eval_ofNode`,
   `Expr.eval_define`; `expr_ofNode`, `expr_define` in the index), by
   induction on the fuel, a node's operands coming before it. So the
   netlist's values solve the module's wire equations, and they are its
   only solution (`Plan.Solution`, `Plan.solution_unique`;
   `printed_solution_unique` in the index): a reading of the names in
   which every wire is its definition's value and every extern call, which
   an instance drives, is the netlist's reads every name as its node's
   value, since the equations are acyclic and in order. An expression's
   value depends only on the names it reads (`Expr.refs`,
   `Expr.eval_congr`), a wire's definition reads only nodes before it
   (`Expr.refs_define_lt`), and with the plan's fuel every unfolding
   reads only wires and extern calls (`Expr.refs_ofNode_named`), so by
   strong induction on the node a solution reads each wire as the
   netlist does. In the plan of the
   module (`Verilog.plan`) every tree has fuel for the whole netlist
   (`Expr.eval_ofNode_all`), and the netlist of `build` is well formed
   (`build_wf`), so every root evaluates to its node's value
   (`Plan.eval_unfold`), every wire's definition to its node's
   (`Plan.wires_sound`) and every extern call's argument to its operand's
   (`Plan.calls_sound`). Read from the plan's expressions as `Built.step`,
   `Built.outputs` and `Built.fired` read the nodes (`Plan.step`,
   `Plan.outputs`, `Plan.fired`), the printed module's tick is the
   netlist's (`Plan.step_eq`, `Plan.outputs_eq`, `Plan.fired_eq`), and
   so, for a well-formed design, the cycle semantics'
   (`Design.printed_step_wf`, `Design.printed_outputs_wf`,
   `Design.printed_fired_wf`; `printed_wires`, `printed_step`,
   `printed_outputs`, `printed_fired` in the index), whichever solution
   of its equations the module's names are read by (`Plan.stepWith`,
   `Design.printed_step_any` and its kin; `printed_step_any`,
   `printed_outputs_any`, `printed_fired_any`). The names the printer
   invents are pairwise distinct and no reserved words (`names_fresh`,
   `Tuna/Proofs/NetlistNames.lean`: `fresh` never returns a taken name,
   by counting, and `sanitize` never a keyword). What is left unverified
   is the text: `Expr.print`, SystemVerilog's reading of it, and the
   scaffolding of registers, memories and instances.

## Optimizations

An optimization rewrites a design and comes with a proof that the design
still does the same. Bluespec's compiler does a great deal of this (its
scheduler fits as many rules as it can into a cycle, splits rules on
`if`, merges calls in exclusive branches, folds constants, drops dead
rules); Tuna's optimizations are written in `Tuna/Opt/` and proved in
`Tuna/Proofs/Opt.lean` against the relations of
`Tuna/Semantics/Equiv.lean`, whose theorems are in
`Tuna/Proofs/Equiv.lean`. This section is the framework: what an
optimization is, what it must preserve, and what is proved once so that
each optimization proves only what is its own.

**Where.** An optimization runs after flattening, on the top module's
body: in a flattened design every rule and every method body is in one
place, the children are registers, memories, externs and the tokens of
former sub-modules, and the three backends take exactly this. The
state and the log of a node depend on its children only, not on its
body (`Module.State`, `Module.Log`), so an optimized body has the same
states and logs as the original by definition and the theorems need no
map between them, unlike flattening's `flatState`. An optimization is a
function on the body's parts, `BodyOpt`, its rules, method bodies and
schedules without the interface (`Body.Parts`), built back into a body
with the interface it had (`Body.ofParts`), so that the node takes the
optimized body without a cast; `Design.applyTop` applies it to the top
node and leaves a design whose top is a leaf alone. `Design.optimize` is
`Opt.default`, every pass in order. `tuna opt` prints the flattened,
optimized design, and `check`, `run`, `fire`, `verilog`, `images`, `cpp`
and `testbench` take it by default, with the compiler's own
optimizations (`Flags.optimized`, *Certificates*); `--no-opt` is the one
switch that turns all of them off, the design then taken as written
(flattened with `--flatten`) and compiled as Kôika's compiler did
(`Flags.plain`), and `--mode strict` takes the design as written too,
since the optimizations are proved for `fjfj` only (`Driver.prepare`,
*Conventions*). `run --plain` is `run --plain --no-opt --flatten`'s
trace but for the failures of the rules dropped, which `Test/Opt.lean`
checks on every example; the `rtl-*-trace` targets check the optimized
RTL against `run --rtl`, and `rtl-fsm-no-opt-trace` and
`rtl-decode-no-opt-trace` that of `--no-opt` against `run --rtl
--no-opt`. What stays on either way is the baseline, not an
optimization: the smart constructors' constant folding and Kôika's §6.4
multiplexer rules (*Circuits*), and the netlist's hash-consing and
peephole rules (*SystemVerilog*). No
example of the registry or of `examples/` changes under `Opt.default`:
their constants are folded and their rules live already.

**What is preserved.** The mode is `Mode.fjfj`, the one the backends
implement: `Mode.strict` aborts a second value call of one method within
a rule, which a well-formed design may make with a unit argument, so an
optimization that moves or drops a value call may change what strict
mode does, as flattening already does. Two things are preserved, one per
semantics, and the ORAAT theorem relates them:

- a tick (*Semantics 2*): from every state, with every environment and
  resets, the optimized design's tick of every clock ends in the same
  state, with the same log and the same results for the environment,
  failures told apart only up to their reasons, as `Design.flatten_tick`
  says of flattening. Which rules fired is reported separately
  (`Body.SameFired`): an optimization that drops or renames a rule
  changes the names a tick reports without changing what the design
  does, and one that swaps two rules changes their order;
- the kernel (*Semantics 1*): the optimized body's denotation and the
  original's refine each other (`Body.KernelEquiv`, `Denot.Refines` both
  ways), so by trace inclusion (theorem 4) the environment can see of one
  whatever it can see of the other. A schedule is not part of the kernel
  denotation, so an optimization of the schedule alone preserves it by
  definition, and ORAAT (theorem 1), for every schedule, explains each
  tick of the optimized design by the kernel, that is, by the original's
  rules.

**The relations**, from the inside out, each a congruence for the
contexts above it (`Tuna/Proofs/Equiv.lean`):

1. actions: `Action.CycleEquiv a a'` says that against any children, any
   invokers of theirs, state, logs, environment and calls so far, the
   two run the same within a cycle: both fail, or both succeed with the
   same value, the same log and the same α, under `Agree` (β is left
   out: `Mode.fjfj` records it and never reads it); `Action.EvalEquiv`
   says the same of the kernel's `eval`; `Action.Equiv` is both. They
   are congruences for every context of `Action` (`let_`, `seq`, `ite`,
   operators, call arguments), so a local rewrite that is sound at a
   node is sound when `Action.rewrite` applies it at every node, children
   first;
2. bodies over the same children: `Body.TickEquiv O cs p p'` says the
   methods of the two parts run the same within a cycle and their
   schedules, run as the top module's or as an `inst` item at any path,
   leave the same log and results; `Body.KernelEquiv subs p p'`;
   `Body.Equiv` is both. Rules whose bodies are equivalent and methods
   whose bodies are make the parts tick-equivalent
   (`Body.Parts.mapActions`), and a body's kernel denotation is a
   congruence of its rules' and methods' `eval`;
3. items of a schedule: `Body.ItemsCommute O cs b c x y` says that
   running `x` then `y` or `y` then `x` leaves the same log and results.
   Two rules that call no instance in common commute (`Rule.Disjoint`:
   a rule's run depends on the state and the log at the instances it
   calls only, leaves the others' logs as they were, and logs with
   disjoint supports append in either order), and so do two exclusive
   rules (`Body.Exclusive`: at most one of them can fire from any log,
   and after one fires the other fails). Both have a static form over
   leaf children, registers, memories, externs and childless nodes
   (`Module.LeafChildren`), which the top of a flattened design has:
   two rules are *independent* (`Rule.Independent`) when every instance
   they share both of them only read, and they commute, since a read of
   a leaf returns what the state and the earlier rules' writes say and
   marks itself only (Kôika's Read0 and Read1 check the writes), so each
   rule runs as it would have alone and the two logs append in either
   order; two rules whose bodies are `if g then body else abort`, a
   `when` (`Action.guard?`), with guards that read only and that
   `Action.disjoint` tells apart (`g` and `¬g`; two unsigned comparisons
   of one `e` with constants, or their negations, whose intervals of `e`
   are disjoint, as `e == c₁` and `e == c₂` with `c₁ ≠ c₂` or `e <u 3`
   and `e >u 5` (`Action.bound?`); a conjunction with such a conjunct
   against the other, or a disjunction both of whose disjuncts are; the
   shared `e` found by the structural equality `Action.beqHet`) are
   exclusive (`Rule.ExclusiveGuards`): after one fires, the other's guard
   fails or is false, since a port-1 read the guard made forbade the
   body's port-0 write of that register (Write0 checks `rd1`), a port-0
   read or an extern's read after a write fails, and a childless node
   reads nothing. Conflict-free rules, Bluespec's CF, are either
   (`Rule.ConflictFree`), and they commute. A schedule with two adjacent
   commuting items swapped is tick-equivalent to the original, and
   swapping is the step every reordering is made of: `Opt.reorder c
   order` puts the schedule of `c` in the order asked for as far as the
   analysis allows, a stable insertion in which each item moves left
   past the items it should precede while both are conflict-free rules
   and stops at the first that is not, so that when every pair the order
   inverts is conflict-free the result is the order itself; it is a
   sequence of swaps of adjacent commuting items, each of which keeps
   every tick, and a change of the schedule alone, so it keeps the
   kernel;
4. the design: a tick-equivalent top body gives a design that ticks the
   same (`Design.applyTop_tick`), hence runs the same over any list of
   cycle events, and its kernel is the original's.

**Soundness of a pass** is then the local fact: for `Opt.foldConsts`,
that each rewrite of `Opt.foldStep` is an `Action.Equiv` (an operator on
constants is its value, a conditional on a constant condition is the
branch taken, `skip` before an action is that action), which `rewrite`
and `mapActions` lift to the design; for `Opt.dropDeadRules`, that a
rule whose body `Action.alwaysFails` never changes a log in either
semantics, so dropping it and its schedule items keeps every tick's log
and results and the kernel's steps; for `Opt.reorder`, that conflict-free
rules commute. Each pass's theorem is stated in `Tuna/Theorems.lean`
with the others.

**Bluespec's optimizations, in these terms.** Constant folding, CSE of
value calls (a value call reads the beginning-of-cycle state and the
marks it leaves are idempotent) and merging a method's calls in
exclusive branches into one call with a muxed argument are tick
equivalences of the body. Dropping rules that never fire is a tick
equivalence up to the names reported. Reordering a schedule so that
rules that do not conflict fire together, Bluespec's scheduler, is a
sequence of swaps of commuting items when it keeps a tick's result, which
is what `Opt.reorder` does with the conflict analysis (Bluespec's
conflict-free relation; its sequentially composable pairs, which fire
both in one order only, such as a port-0 read before a port-0 write of
one register, are not swaps), and otherwise, since the kernel ignores
schedules, a change ORAAT explains: every tick of the reordered design is
a run of the original's rules; what such a reordering gains is measured,
not proved. Which order to ask for, urgency, is the scheduler's policy,
not a theorem. Splitting a rule on
`if` into two exclusive rules is a kernel refinement in both directions
(each half's step is the whole rule's, and the rule's step is one
half's), not a tick equivalence in general: the second half's condition
can see the first half's port-0 writes through `rd1`, and an abort in
one branch no longer aborts the other. Aggressive implicit conditions
(a method's readiness guarding only the branch that calls it) is what
Tuna's semantics do already, since a call that fails aborts the rule
wherever it is. Exclusivity-aware muxes and the scheduler's conflict
matrix are the circuit compiler's business (*Circuits*): the writes of a
port merge as an and-or, one-hot by the semantics with no static condition
(`LeafLog.mergeGated`, *The compiler*, unless `--no-opt`), its logs are muxed per branch, a
port that no earlier rule touches folds out of a rule's `wf`, and the
conflict analysis is its certificate: the checks
between conflict-free rules are left out (*Certificates*, under *The
compiler*), so that the analysis has a second client besides
`Opt.reorder`.

**Limits, for now.** Only the top node is optimized, so sub-modules are
optimized by flattening first; an optimization of a child in place would
need the cycle-level analogue of the refinement congruence (`Body.denot_refines`),
relating the states of two trees. Well-formedness of the optimized design
is checked by `tuna check` rather than proved preserved, and ORAAT for the
optimized design assumes it. The conflict analysis holds over leaf
children only, which is where optimizations run; within a tree it would
need the same facts of a node's methods, which a childless node's have
trivially. It tells reads from writes and no finer: on one register, only
two reads commute (a read before a write of either port fires in that
order only), so this is the whole of what commutes; it analyses pairs of
rules only, so the environment's `value` and `action` items and the
`inst` items of an unflattened schedule are barriers a rule does not
pass; and `Action.disjoint` knows the shapes above and no arithmetic
beyond intervals of one expression bounded by constants: `x <u 3` and
`x >u 5` are told apart, but not signed comparisons nor a negated
equality, which have no interval (`x <s 0` and `0 <s x`), nor two
comparisons of two expressions (`x <u y` and `y <u x`). The rules a
reordered schedule reports come in the new order (`Body.SameFired` does
not hold of it), a permutation of the original's, proved
(`Body.PermFired`, `reorder_fired`), the failures by name only.
The circuit compiler uses the analysis as its certificate (`Body.skipCheck`,
`Certificate.static`, proved sound), and the SystemVerilog backend emits
what it compiles; the environment's items are certified as rules are, when
independent of the rule (`Action.Independent`), so one of them before the
rules, at a leaf they share, keeps the check there only if it or the rule
writes the leaf.

## Why no wires

Bluespec's `Wire`/`RWire`/`PulseWire` carry a value within one clock
cycle and forget it. That is a *cycle* notion with no kernel meaning: in
a one-rule-at-a-time world there is no cycle boundary at which to forget.
Kôika's answer is a register written at port 0 and read at port 1, which
has the same forwarding and a sane kernel meaning (a plain register). A
"valid this cycle only" bit needs the value cleared every cycle, which
with two ports costs a rule; a front end can emit that, and a later
clocked `wire` primitive with an explicit cycle-local meaning is possible
if the pattern matters. We keep the core honest about ORAAT first.

## Conventions

- One file per concept under `Tuna/`, grouped by stage, in import
  order: `IR/` (`Types`, `Prims`, `Syntax`), `Semantics/` (`State`,
  `Kernel`, `Cycle`, `Force`, the forced tick the compiled code runs, and
  `Refinement` and `Spec`, the definitions the refinement theorems are
  about), `Check/` (`WellFormed`, `Lint`), `Flat/` (`Basic`, flat modules
  and their leaves, and `Flatten`), `Circuit/` (`Basic`, the circuits, and
  `Compile`), `Backend/` (`Verilog`, `Cpp`, `Testbench`) and `Concrete/`
  (`Surface`, `Parse`, `MemFile`, the image files, `Elab`, `Pretty`);
  `Externs`, `Stimulus`, `Theorems`, and the `Examples` and `Driver` of libraries of their own,
  at the top. A file's path is its module (`Tuna/Semantics/Cycle.lean` is
  `Tuna.Semantics.Cycle`); the Lean namespaces (`Tuna.Module`,
  `Tuna.Circuit`, …) are those of the definitions, not of the files.
  `Tuna.lean` imports the whole library.
- Lean's module system, as the toolchain's demo: `module`, `public`,
  and `@[expose]` on every definition whose unfolding matters to types
  or proofs (most of them).
- `autoImplicit` off, warnings are errors.
- Names in the IR (instances, methods, rules, variables, clocks, resets)
  are strings, and only for printing and diagnostics; references are
  positional.
- Tests are `depot.lean.test` targets with `#guard`s and theorems, and
  the paper's examples are reproduced as they are written there.
- `Tuna.Concrete.Pretty` is the concrete syntax, close to the Kôika
  paper's, and what goldens and the driver print (`Design.toString`, 80
  columns); `Tuna.Concrete.Parse` reads it back (*Concrete syntax*). A
  binder that would shadow a name in scope prints as `x_1`. A module's instances print in
  scope order. A memory is declared `mem rf : [bits 2] bits 8 @clk =
  [...]`, with its initial contents: one value if every entry holds it,
  else the entries without the zeros at the end or the most common value
  and the entries that differ, `[default v; 3: x]`, whichever is shorter.
  An action call whose argument is a concatenation prints it as two
  arguments, so a memory's write reads `rf.wr0(a, d)` and its read
  `rf.rd0(a)`. Statements are one per line wherever they are, and an
  `abort` whose type no position gives is written `(abort : bits 8)`.
- `Examples.all` lists every example design with its oracle, the
  library's after the example's own externs. The `tuna` program (`list`,
  `externs`, `print`, `flatten`, `opt`, the design flattened and optimized
  (*Optimizations*), `check`, `run`, `fire`, `verilog`,
  `images <example> <dir>`, which writes the `$readmemh` files of the
  images that the SystemVerilog's library instances read, `cpp`,
  `testbench`, `parse`, on an example or a design file, and the
  options `--mode`, for `run` and `fire`, `--flatten`, for every command
  that takes an example, `--no-opt`, for `check`, `run`, `fire`,
  `verilog`, `images`, `cpp` and `testbench` (`Driver.optimizedCommands`),
  which by default take the design as `opt` prints it and compile it
  with every optimization (`Flags.optimized`), and with `--no-opt` take it
  as written, flattened with `--flatten`, and compile it as Kôika would
  (`Flags.plain`: every check kept, writes merged by priority, no
  folding), as they do in mode `strict`, since the optimizations are
  proved for `fjfj` only (`Driver.prepare` makes the design a command
  takes, `Options.optimizes` says whether), `--plain`, `--rtl` and
  `--stimulus <file>`, for `run`, and `--externs`, for `verilog`) is
  `Driver.exec`, a pure function from arguments to output, files to write
  (`Output.files`, which `main` writes) and exit code,
  tested with `#guard`s; `Driver.main`, which `Main` runs, reads the design
  and stimulus files it names. Both take the registry the names refer to,
  `Examples.all` by default: the test program of `Test/Cpp.lean`
  (`cpp--bin`) is `Driver.main` on the examples and that file's designs,
  so the `sim-*` targets give both programs the same arguments. One table
  says which commands each option applies to (`Driver.optionTable`), and
  an option given to any other is an error (`tuna: --mode is an option of
  run and fire only`, exit code 2) rather than ignored, as `tuna cpp
  --mode strict` would otherwise print the `fjfj` model, the only one the
  simulator and the circuits have. The `cli-*` targets run the binary
  itself.
- A `let` before a `;` prints in parentheses, `(let x = e in a); b`: its
  body is not indented, so without them `b` would read as part of it.
  Flattening makes such sequences (an inlined action call followed by
  more code).
- Proofs live in `Tuna/Proofs/`, so that the code modules hold the
  compiler itself: the theorems (`Oraat`, `OraatTree`, `Flatten` with
  `FlattenCycle` and `FlattenKernel`, `Compile`, `Refinement`, `Spec`) and
  the lemmas about the definitions of each code module, which no
  definition needs (`IR`, `Semantics`, `WellFormed`, `Flat`, `Circuit`,
  `Externs`; those of `Tuna.Circuit.Compile` are in `Compile`). A code
  module never imports a proof module. It keeps a theorem only when code
  needs it: a cast, a bound or a termination proof of one of its
  definitions, a `Decidable` instance, a `@[csimp]` theorem and what its
  proof uses (all of `Tuna.Semantics.Force`), each marked with the
  definition that needs it, and those that later modules' code needs in
  a last section, *Lemmas the definitions need*. `Tuna/Theorems.lean`
  restates every theorem, and states the ones still to prove.
- Proof style. A proof by induction on a semantics or a compiler is
  `fun_induction f …`, one case per equation of `f` and per outcome of
  each match it makes, with every variable the induction hypotheses must
  vary in `generalizing` (the result variables), then `all_goals try
  grind [f]` and the surviving cases by hand, each under a comment naming
  what it is in the semantics (`Body.eval_sim` is the model); a case
  analysis on a function's result is `fun_cases` (after `generalize` of
  an argument that is not a variable). `grind` takes the equations it
  needs (`grind [f]`, or `grind only […]` from `grind?` where plain
  `grind` is slow); it does not unfold definitions (`unfold D at h ⊢`
  first) nor build terms (`cases h` on an `.ok = .ok` equation before it,
  so that lemmas about `updateAt … k` can match), and facts inside
  structures reach it by `have`. The rewrite rules it uses everywhere
  (`updateAt_same`, `updateAt_ne`, the logs' `append_empty`, …) are
  `@[grind =]` in `Tuna.Proofs.Semantics`, which every proof module
  imports, with the generic lemmas about `Agree`.
  Four tactics stand for the case analyses that recur, as macros in
  `Tuna.Proofs.Tactics`: `split_ok h` (a `match` hypothesis equal to
  `.ok`, its failing arms closed), `split_result h` (a hypothesis about
  a match on a result, the goal rewritten by each arm's equation),
  `past_end hk [defs]` (an index past the end of a concrete interface or
  scope) and `ports m` (a register's or memory's method index, by port).
  Syntax is declared there only: declaring it costs a module about half
  a second, importing it nothing. Costs to know: a `fun_induction` is
  0.6–0.8 s per call (the unfolding induction principle applied to some
  twenty cases), which is what made the proof modules 18% slower than
  before the rewrite for a quarter fewer lines; `simp_all only […]` is
  much cheaper than `simp_all […]`; `bv_decide` is not used, since its
  proofs add the axiom `Lean.ofReduceBool`, which `Test/Theorems.lean`
  would report, and since Lean 4.36 (whose `grind` has homomorphism
  rules for the bit-vector operators) `grind` proves the identities that
  were done by `ext` and cases, such as the sign extension of a sign bit
  being an arithmetic shift past the width (`bv_ashr_out`), so try it
  before a hand proof; neither `grind` nor `simp` identifies a method's type
  `iface.values[m].ret.denote` with the `BitVec n` it computes to, so a
  lemma about a method is stated at the goal's exact type.

## Next steps

Done: memories (`Mem`, `Module.mem`), with per-address state and
forwarding, whole-memory conflicts and one write per port per cycle;
flatten, with its theorems for both semantics; the ORAAT theorem for
flat designs and, through flatten, for module trees; refinement and its
congruence; the compiler of flat modules to circuits (Kôika §6), which
every flattened design is, with its correctness proof (theorem 3), and a
SystemVerilog emitter, whose netlist is proved to compute what the
circuits do for well-formed designs (theorem 6); the theorem index (`Tuna.Theorems`); the conflict
rules of an extern's ports (a value call after an action call of an
earlier rule aborts, and so does an action call after one of a later
method), compiled; ORAAT with externs, for flat designs and through
flatten for trees, for oracles with `Oracle.CallDrivenOn`; externs
sampling the resets of a tick's clock after their calls, compiled and
emitted, so that ORAAT with externs holds whatever their resets do; a
reset reaching an extern only if it is declared on a clock of one of the
extern's methods, in the kernel, the cycles, the circuits, the simulator
and the SystemVerilog alike, the library's modules with a synchronous
and an asynchronous reset port;
relational specifications and the congruence with relational children
(`Body.denotRel`, `Body.denotRel_refines`); a parser and
elaborator for the concrete syntax, so the driver reads `.tuna` files;
a Cuttlesim-style C++ simulator, compared with the cycle semantics on
every example; the log named after each schedule item, so that compiled
circuits are evaluated and emitted in linear time (*Cost*); stimulus
files, which drive the inputs and assert the resets of `tuna run` and of
the simulator alike, compared on both; a library of externs bound by
name, with Lean specifications for `tuna run` and C++ providers for the
simulator, compared cycle by cycle, and `tuna check` holding a design's
externs to it; library externs generic in their clock; SystemVerilog
modules for the library's externs, which the emitter instantiates and
appends; memories written down exactly by the printer, the C++ and the
SystemVerilog up to one limit that all of them refuse alike above, the
plain trace digesting every entry, and a clock or reset declared twice
made a problem (*Agreement*); the SystemVerilog simulated with Verilator
by a generated testbench (`tuna testbench`) that runs the simulator's
stimuli and prints the plain trace the RTL can show, compared byte for
byte with `tuna run --plain --rtl` on every design the C++ simulator is
compared on, the library's modules with the specifications cycle by
cycle as the providers are, each rule's fire a named wire, and every
design but four synthesized by Yosys (*SystemVerilog*); memory image files
(`.hex`, `.bin`, `.mif`) read by the front end for memories and externs
(`= file "cpu.mif"`); extern instances with arguments in the IR (a number
or an image), which the oracle, both semantics, the proofs, flattening,
the compiler and every backend keep; library externs generic in their
widths (`Extern.fit`), and `bram`, a synchronous block RAM or ROM booted
from an image, with its specification, a C++ provider and a SystemVerilog
module that Yosys maps to an iCE40's block RAMs, compared cycle by cycle
on all three sides (*Externs*); the Kôika prototype's pipelined CPU as a
design file, booted from its image, halting with the prototype's final
state, compared on all three sides and synthesized to block RAMs (*A
larger example: the CPU*); the eGPU's integer core with predicates and
data-dependent loops as a design file of eight SPs, ten programs loaded
through its host port and checked against its toolchain's emulator on the
C++ simulator and the RTL, placed and routed for an ECP5 (*The eGPU*); the concrete syntax's sugar, operators by a
precedence the parser and the printer share, `!=`, `>u`, `>=u`, `>s`,
`>=s`, `&&` and `||`, `when` guards, `match`, named constants,
literals typed by their position, bundle types with named fields and
named modules with type parameters, read as the core forms that `tuna
print` writes, the CPU rewritten with it to the same design (*Concrete
syntax*); a two-element FIFO of two `fifo1`s and a rule, `fifoPipe` over
it compared on all three sides, and its refinement of the arbitrary
queue, a module with a rule of its own refining a specification that no
list queue states (*Theorems*, item 4); the proofs rewritten with
Lean's automation, a quarter shorter, in the style of *Conventions*
(functional induction and `grind`, the rewrite rules of the semantics
marked for `grind`, the recurring case analyses as four tactics); the
optimization framework (*Optimizations*): bodies as parts, local
rewrites, remapped schedules, the relations each pass preserves and
their congruences up to a design's runs, constant folding and dead
rules, `tuna opt`, and the one switch `--no-opt` that leaves every
optimization out, of the design and of the compiler; and the static conflict analysis for the
scheduler, independent rules and exclusive guards proved to commute over
leaf children, with the reorder pass (*Theorems*, item 5).

In rough order: a `ddr` module that synthesizes (a RAM without reset
behind one valid bit per word, which the reset clears), so that `dma` and
`clockDomains` synthesize too, and memories (`mem`, whose reads are
combinational) mapped to a device's RAM rather than flip-flops, so that
`wideState` synthesizes in seconds and gets its target back (a design that
wants a block RAM now has `bram`); placement and routing of the synthesized
designs with nextpnr, for their area and frequency on a device (*Cost*);
libraries of externs outside Tuna (a design file naming a Lean module of
specifications, a header of providers and a file of modules); a `bram`
with two read ports or a write-first mode, if a design needs one; sharing
within a stage (a `let`
wire) if evaluation within a rule ever matters; a clocked wire primitive
if needed; for the concrete syntax, what the CPU's port still writes at
length (*A larger example: the CPU*, what remains verbose): functions of
actions, a static bit select, width parameters of named modules, a
functional update of bundles.
