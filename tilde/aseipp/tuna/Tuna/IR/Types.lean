-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

/-!
# Types, interfaces and registers

The static vocabulary of Tuna, as in the sections "Types and values" and
"Interfaces, scopes, registers" of `notes/design.md`. Every value is a bit
vector. Code knows an instance only through its interface, the methods it
offers, and refers to instances and methods by position. Registers and
memories are the two kinds of instance the language provides itself.
-/

@[expose] public section

namespace Tuna

/-- The types of Tuna values. There is one kind, bit vectors of a width: a
front end lays structs, enums and arrays out as bits before they reach the
core. Written `.bits w` and matched as `.bits w`, like a one-constructor
inductive. It is a structure so that the projection Lean uses for such a
match is `Ty.width`, which `simp` and `bv_decide` understand; a match on an
inductive with one constructor compiles to an anonymous kernel projection
that they reject. -/
structure Ty where
  /-- Bit vectors of the given width. -/
  bits ::
  /-- How many bits a value of the type takes, which is all a type says. -/
  width : Nat
  deriving DecidableEq

namespace Ty

/-- Prints a type the way it is written, `Tuna.Ty.bits w`. -/
instance : Repr Ty where
  reprPrec τ prec := Repr.addAppParen ("Tuna.Ty.bits " ++ repr τ.width) prec

/-- The Lean type of a Tuna type's values: `(bits w).denote` is `BitVec w`.
It is reducible so that instance search sees `BitVec` through it, at a
known width and at an unknown one: arithmetic, equality and `bv_decide`
apply to Tuna values as they are, with no casts. -/
abbrev denote (τ : Ty) : Type := BitVec τ.width

/-- The type with one value, `0#0`: the argument of a method that takes
none, and the result of an action evaluated only for its effects. -/
abbrev unit : Ty := bits 0

/-- The type of conditions; `1#1` is true. -/
abbrev bool : Ty := bits 1

/-- The type as the concrete syntax writes it: `bits 8`, and `unit` for
`bits 0`. -/
def name (τ : Ty) : String := if τ.width = 0 then "unit" else s!"bits {τ.width}"

end Ty

/-- A value as the traces print it, in Lean's `BitVec` notation: `0x2a#8`,
with as many hexadecimal digits as the width needs, and one at width 0. -/
def showBits {w : Nat} (v : BitVec w) : String := (repr v).pretty

/-- One of a register's or a memory's two ports, Kôika's. Port 0 reads
the value the cycle started with, and its write is visible to later port 1
reads in the same cycle. Port 1 reads the value as port 0 left it, and its
write wins at the end of the cycle. -/
inductive Port where
  | p0
  | p1
  deriving DecidableEq, Repr

namespace Port

/-- The port's number. It is also the position of the port's methods in a
register's interface (`Reg.rd`, `Reg.wr`). -/
def toFin : Port → Fin 2
  | p0 => 0
  | p1 => 1

/-- The port with the given number. -/
def ofFin : Fin 2 → Port
  | ⟨0, _⟩ => p0
  | ⟨_ + 1, _⟩ => p1

end Port

/-- The signature of a value method. A value method returns something
computed from its argument and its instance's state, and changes nothing. -/
structure ValueSig where
  name : String
  arg : Ty
  ret : Ty
  /-- The clock domain of the state the method reads. A caller on another
  clock may still call it; that is how a synchronizer is written. -/
  clock : String
  deriving DecidableEq, Repr

/-- The signature of an action method. An action method changes its
instance's state as a function of its argument, and returns nothing. -/
structure ActionSig where
  name : String
  arg : Ty
  /-- The clock domain of the state the method changes. Only rules and
  methods on the same clock may call it. -/
  clock : String
  deriving DecidableEq, Repr

/-- When a reset takes effect. Both kinds are sampled at a tick of the
reset's clock; an asynchronous reset also takes effect between ticks. A
reset reaches the registers that name it, the levels that read it and the
externs that list it among their reset ports, and nothing else. -/
inductive ResetKind where
  | sync
  | async
  deriving DecidableEq, Repr, Inhabited

/-- The level of a reset's wire at which the reset is asserted: `high`,
the default, asserted at 1, or `low`, asserted at 0 (`rst_n`). It is a
property of the signal's representation and not of its meaning: the
semantics speaks only of a reset being asserted, a level reads `true` when
its reset is asserted whatever its polarity, and a stimulus asserts a reset
by name. It matters where a wire exists: the design's ports in the
SystemVerilog and the testbench that drives them, the wire of a derived
reset, and the glue that feeds an extern's `rst` and `arst`. -/
inductive Polarity where
  | high
  | low
  deriving DecidableEq, Repr, Inhabited

/-- The wire's value at which a reset of polarity `p` is asserted. -/
def Polarity.assertedLevel : Polarity → Bool
  | .high => true
  | .low => false

/-- A reset port of an interface: its name, the clock port of the same
interface it belongs to, its kind, and its polarity, `high` unless said
otherwise. A reset is a port of the module that has it, as a clock is
(`Interface.resets`): the design's resets are its top module's ports, and
a sub-module's are bound to its parent's. -/
structure ResetPort where
  name : String
  clock : String
  kind : ResetKind
  polarity : Polarity := .high
  deriving DecidableEq, Repr

/-- What the code around an instance may do with it, and what it is
connected to: its clock and reset ports, in port order, and the methods
it offers, *value* methods to observe its state and *action* methods to
change it, each on one of its clock ports. Code refers to a method by its
position in one of these lists; names are for printing. A port is named
in the instance's own names: a module's ports are what its registers,
rules and methods name (see "Modules" in `notes/design.md`), and how they
are connected to its parent's is the parent's to say (`Body.binds`). The
ports of an interface share one namespace: a name is a clock or a reset,
never both. -/
structure Interface where
  /-- The clock ports, in port order. -/
  clocks : List String
  /-- The reset ports, in port order, each on one of `clocks`. -/
  resets : List ResetPort
  values : List ValueSig
  actions : List ActionSig
  deriving DecidableEq, Repr

/-- The interface without ports or methods. -/
def Interface.empty : Interface := ⟨[], [], [], []⟩

/-- The interface with the clock ports `cs` and the reset ports `rs` and
no methods, of a module that only runs its own rules, such as a design with
no inputs or outputs. -/
def Interface.onClocks (cs : List String) (rs : List ResetPort := []) : Interface :=
  ⟨cs, rs, [], []⟩

/-- The clocks of the methods of `I`: of its value methods, then of its
action methods, each once, in that order. They are among its clock ports
in a well-formed design (`Problem.undeclaredClock`). -/
def Interface.methodClocks (I : Interface) : List String :=
  (I.values.map (·.clock) ++ I.actions.map (·.clock)).eraseDups

/-- Whether `c` is a clock port of `I`. -/
def Interface.hasClock (I : Interface) (c : String) : Bool := I.clocks.contains c

/-- The reset port of `I` called `rs`, if it has one. -/
def Interface.resetPort? (I : Interface) (rs : String) : Option ResetPort :=
  I.resets.find? (·.name == rs)

/-- How an instance's ports are connected to the ports of the module it is
in: each of its clock ports to a clock port of the module (`clock`), and
each of its reset ports to a reset port (`reset`), by name. An instance's
ports are its own names, those of its interface; the module it is in sees
them through its binding (`Body.binds`), so a child's port `x` is its
parent's `clock x` or `reset x`. The functions are total, so that a
binding composes along a path without knowing the ports (`comp`); a name
that is not a port of the instance maps to whatever the binding says,
which nothing reads. See "Modules" in `notes/design.md`. -/
structure Binding where
  clock : String → String
  reset : String → String

namespace Binding

/-- Every port connected to the port of its name: the binding of a leaf,
which names its parent's ports (the leaf convention), and of a sub-module
whose ports are named as its parent's. -/
def id : Binding := ⟨fun x => x, fun x => x⟩

/-- The binding of a grandchild through a child: `τ` connects the
grandchild's ports to the child's, then `σ` the child's to the parent's.
A flattening composes the bindings along a leaf's path. -/
def comp (σ τ : Binding) : Binding :=
  ⟨fun x => σ.clock (τ.clock x), fun x => σ.reset (τ.reset x)⟩

/-- The binding of the pairs `(port, parent's port)` of `clocks` and of
`resets`; a name not listed is connected to the port of its name. -/
def ofLists (clocks resets : List (String × String)) : Binding :=
  ⟨fun x => (clocks.lookup x).getD x, fun x => (resets.lookup x).getD x⟩

/-- The clock ports of an instance with interface `J` that the binding `σ`
connects to the parent's clock `c`, in `J`'s port order: those that tick
when `c` does, whose schedules a tick of `c` runs, in that order. -/
def ticking (σ : Binding) (J : Interface) (c : String) : List String :=
  J.clocks.filter fun c' => σ.clock c' == c

/-- `σ`, the binding of a module at `path` to the top's ports, extended by
the module's derived resets `names`: each is the top's reset named by its
path joined with dots, `q.srst`, where a flattening hoists it, and the
other names are `σ`'s. A flattening binds the leaves below the module
through it, so that a register on the module's derived reset `srst` is
on the flattening's `q.srst`. -/
def withDerived (σ : Binding) (path : List String) (names : List String) : Binding :=
  ⟨σ.clock, fun x => if names.contains x then String.intercalate "." (path ++ [x]) else σ.reset x⟩

end Binding

/-- The interface `I` as the module its ports are connected to by `σ`
sees it: its clock ports, its reset ports (names and clocks) and its
methods' clocks renamed through `σ`. The meaning of an extern is its
oracle's on its own interface (`Oracle.denot`), not on this one; it is
what the backends and the printer name an extern's ports by. -/
def Interface.through (σ : Binding) (I : Interface) : Interface where
  clocks := I.clocks.map σ.clock
  resets := I.resets.map fun r => { r with name := σ.reset r.name, clock := σ.clock r.clock }
  values := I.values.map fun v => { v with clock := σ.clock v.clock }
  actions := I.actions.map fun a => { a with clock := σ.clock a.clock }

/-- The instances a module body can see, each with a name for printing and
the interface it offers. Code refers to an instance by its position,
`Fin S.length`, as it refers to a variable. -/
abbrev Scope := List (String × Interface)

/-- An argument of an extern instance, which says which instance of the
extern it is (`Module.extern`): a number, or an image, the initial contents
of a memory the extern keeps, as the entries that do not hold 0, `(address,
value)`, in address order (`MemFile.Image`). An extern says which arguments
it takes, and with which values (`Externs.Extern.checkArgs`). -/
inductive ExternArg where
  | nat (n : Nat)
  | image (entries : List (Nat × Nat))
  deriving DecidableEq, Repr, Inhabited

/-- The arguments of an extern instance, by name, in the order written:
none for most, `[("image", .image entries)]` for a RAM or ROM with
initial contents. -/
abbrev ExternArgs := List (String × ExternArg)

/-- The interface of the level of a reset port on the clock port
`clock`, the leaf through which code reads it (`Module.rst`): the clock
port, no reset port (the reset it reads is the leaf's own, `Module.rst`'s
name, a port of its parent), and one value method, `asserted`, taking
nothing and returning whether the reset is asserted, on that clock, and no
action method, since only the environment sets a level. -/
def Interface.resetLevel (clock : String) : Interface where
  clocks := [clock]
  resets := []
  values := [⟨"asserted", .unit, .bool, clock⟩]
  actions := []

/-- A register, one of the two modules the language provides itself: a
value of type `ty` that rules read and write through two ports
(`Reg.iface`). -/
structure Reg where
  ty : Ty
  /-- The clock at whose ticks the register takes the value written: a
  clock port of the module the register is in. -/
  clock : String
  /-- The reset that puts `init` back, if the register has one: a reset
  port of the module the register is in. -/
  reset : Option String
  /-- The value the register holds when simulation starts, and after a
  reset. -/
  init : ty.denote

namespace Reg

/-- A register of type `ty` holding `init` at first, on the clock `clk`
and without a reset unless told otherwise. -/
def mk' (ty : Ty) (init : ty.denote) (clock : String := "clk")
    (reset : Option String := none) : Reg :=
  { ty, clock, reset, init }

/-- Written by hand because `init`'s type depends on `ty`, which `deriving`
does not handle; the output is what `deriving` would print. -/
instance : Repr Reg where
  reprPrec r _ :=
    Std.Format.bracket "{ "
      (Std.Format.joinSep
        [f!"ty := {repr r.ty}", f!"clock := {repr r.clock}",
         f!"reset := {repr r.reset}", f!"init := {repr r.init}"]
        ("," ++ Std.Format.line))
      " }"

/-- A register's methods, Kôika's four, all on the register's clock:
`rd0` and `rd1` return the value as seen through port 0 and port 1, and
`wr0` and `wr1` write it through port 0 and port 1. Each list is in port
order, so port `p`'s methods are at position `p.toFin` (`rd`, `wr`). Its
one clock port is its clock; its reset is a field of its own (`reset`),
not a port of its interface, since what a register's reset does is the
semantics' to say, not a method's. A leaf names the ports of its parent,
so these are the parent's names (the leaf convention, "Modules" in
`notes/design.md`). -/
def iface (r : Reg) : Interface where
  clocks := [r.clock]
  resets := []
  values := [⟨"rd0", .unit, r.ty, r.clock⟩, ⟨"rd1", .unit, r.ty, r.clock⟩]
  actions := [⟨"wr0", r.ty, r.clock⟩, ⟨"wr1", r.ty, r.clock⟩]

/-- The value method reading `r` through port `p`. -/
def rd (r : Reg) (p : Port) : Fin r.iface.values.length := p.toFin

/-- The action method writing `r` through port `p`. -/
def wr (r : Reg) (p : Port) : Fin r.iface.actions.length := p.toFin

/-- The register as the module its ports are connected to by `σ` sees it:
its clock and its reset renamed through `σ`. A flattening's printer and
backends name a former sub-module's register so (`Body.binds`). -/
def through (σ : Binding) (r : Reg) : Reg :=
  { r with clock := σ.clock r.clock, reset := r.reset.map σ.reset }

end Reg

/-- A memory, the other module the language provides itself: `2 ^ addr`
entries of `data` bits, which rules read and write through two ports
(`Mem.iface`). It is a built-in rather than an array of registers so that
a backend can compile it to a real array (a block RAM), and its semantics
says what such an array can do in a cycle: each entry has its own value,
and a port-1 read forwards a port-0 write to the same address, but the
memory as a whole is the unit of conflicts, as a register is. A cycle
writes it at most once per port, at one address, so the circuit needs one
address, data and enable per write port.

A memory has no reset: block RAMs have none. A design that needs its
memory cleared writes a rule that clears it. -/
structure Mem where
  /-- The width of an address: the memory has `2 ^ addr` entries. -/
  addr : Nat
  /-- The width of an entry. -/
  data : Nat
  /-- The clock at whose ticks the memory takes the values written: a
  clock port of the module the memory is in. -/
  clock : String
  /-- The contents of the memory when simulation starts, by address. -/
  init : BitVec addr → BitVec data

namespace Mem

/-- A memory with `2 ^ addr` entries of `data` bits, each holding `v` at
first, on the clock `clk` unless told otherwise. -/
def mk' (addr data : Nat) (v : BitVec data) (clock : String := "clk") : Mem :=
  { addr, data, clock, init := fun _ => v }

/-- Prints the first entries of the contents `f` of a memory with
addresses of `addr` bits, `[0x00#8, 0x03#8, 0x06#8, 0x09#8]`: the first
`min (2 ^ addr) 8` of them in address order, and `...` after them if the
memory has more. Memories and their states print this way. -/
def formatEntries {addr data : Nat} (f : BitVec addr → BitVec data) : Std.Format :=
  let shown := (List.range (min (2 ^ addr) 8)).map fun i => repr (f (BitVec.ofNat addr i))
  let more : List Std.Format := if 8 < 2 ^ addr then ["..."] else []
  Std.Format.bracket "[" (Std.Format.joinSep (shown ++ more) ("," ++ Std.Format.line)) "]"

/-- Written by hand because `init` is a function: it prints as its first
entries (`formatEntries`). -/
instance : Repr Mem where
  reprPrec m _ :=
    Std.Format.bracket "{ "
      (Std.Format.joinSep
        [f!"addr := {m.addr}", f!"data := {m.data}", f!"clock := {repr m.clock}",
         "init := " ++ formatEntries m.init]
        ("," ++ Std.Format.line))
      " }"

/-- A memory's methods, Kôika's four with an address, all on the memory's
clock: `rd0` and `rd1` take an address and return the entry there as seen
through port 0 and port 1, and `wr0` and `wr1` write an entry through port
0 and port 1. A write takes one argument, the address above the data
(`address ++ data`, the address in the high bits), since a method takes
one; `Mem.splitWrite` takes it apart. Each list is in port order, so port
`p`'s methods are at position `p.toFin` (`rd`, `wr`), as for a
register. Its one clock port is its clock, and it has no reset. -/
def iface (m : Mem) : Interface where
  clocks := [m.clock]
  resets := []
  values :=
    [⟨"rd0", .bits m.addr, .bits m.data, m.clock⟩, ⟨"rd1", .bits m.addr, .bits m.data, m.clock⟩]
  actions := [⟨"wr0", .bits (m.addr + m.data), m.clock⟩, ⟨"wr1", .bits (m.addr + m.data), m.clock⟩]

/-- The value method reading `m` through port `p`. -/
def rd (m : Mem) (p : Port) : Fin m.iface.values.length := p.toFin

/-- The action method writing `m` through port `p`. -/
def wr (m : Mem) (p : Port) : Fin m.iface.actions.length := p.toFin

/-- The address and the data of a write's argument: the high `addr` bits
and the low `data` bits. -/
def splitWrite (m : Mem) (v : BitVec (m.addr + m.data)) : BitVec m.addr × BitVec m.data :=
  (v.extractLsb' m.data m.addr, v.setWidth m.data)

/-! ### What the backends support

The semantics takes a memory of any size: its contents are a function.
Everything that writes a memory down enumerates its entries: the C++
simulator declares an array of them and initializes it, the SystemVerilog
declares one with its initial contents, the printer writes the contents in
the concrete syntax and the plain trace digests them. So there is one
limit, `maxAddr`, which all of them consult through `unsupported?`, and
they refuse a larger memory with the one message it gives. -/

/-- The address width of the largest memory supported: `2 ^ 20`
entries. -/
def maxAddr : Nat := 20

/-- Why a memory called `name` whose addresses have `addr` bits is not
supported, if it is not: it has more than `2 ^ maxAddr` entries. The C++
simulator, the SystemVerilog emitter, the printer, the elaborator, `tuna
check` and the plain trace say this of it. -/
def unsupported? (name : String) (addr : Nat) : Option String :=
  if addr ≤ maxAddr then none
  else some s!"memory {name} has 2 ^ {addr} entries (up to 2 ^ {maxAddr} are supported)"

/-- A memory's initial contents as the backends and the printer write them
down (`Mem.image`): the value of every entry, in address order; the most
common value, the smallest of them if several are equally common; and the
entries that hold another value, as `(address, value)` in address order.
Each writes the contents either entry by entry or as `default` and the
`exceptions`, whichever is shorter in its syntax (for the backends,
`Image.layout`); both say the same. -/
structure Image where
  entries : Array Nat
  default : Nat
  exceptions : Array (Nat × Nat)
  deriving Repr

/-- How the C++ simulator and the SystemVerilog write a memory's initial
contents down (`Image.layout`): one value for every entry, every entry in
address order, or one value for every entry but the exceptions, as
`(address, value)`. -/
inductive Image.Layout where
  | fill (default : Nat)
  | dense (entries : Array Nat)
  | sparse (default : Nat) (exceptions : Array (Nat × Nat))

/-- The layout of the contents `img` in the backends: `fill` if every
entry holds the default, otherwise `dense` when the entries are no more
than the exceptions and the default together, and `sparse` when they are
more. -/
def Image.layout (img : Image) : Image.Layout :=
  if img.exceptions.isEmpty then .fill img.default
  else if img.entries.size ≤ 1 + img.exceptions.size then .dense img.entries
  else .sparse img.default img.exceptions

/-- The most common of `vs`, the smallest of them if several are equally
common, or 0 if `vs` is empty. Boyer and Moore's vote finds the value that
holds more than half of `vs` if there is one, which is the case of every
large memory written down sparsely, in linear time; otherwise the values
are sorted (by merging, which takes `n log n` even when most are equal)
and the first value of the longest run is the one. -/
def mostCommon (vs : Array Nat) : Nat :=
  let (cand, _) := vs.foldl (init := (0, 0)) fun ((c, k) : Nat × Nat) v =>
    if k == 0 then (v, 1) else if v == c then (c, k + 1) else (c, k - 1)
  if vs.size < 2 * vs.foldl (fun n v => if v == cand then n + 1 else n) 0 then cand
  else
    match vs.toList.mergeSort (· ≤ ·) with
    | [] => 0
    | v₀ :: rest =>
      -- The current value and the length of its run so far, then the best
      -- value and the length of its run. A later run must be longer to win.
      let (_, _, best, _) := rest.foldl (init := (v₀, 1, v₀, 1))
        fun ((cur, run, best, bestRun) : Nat × Nat × Nat × Nat) v =>
          let run := if v == cur then run + 1 else 1
          if bestRun < run then (v, run, v, run) else (v, run, best, bestRun)
      best

/-- The initial contents of `m` (`Image`), for a supported memory: it
enumerates all `2 ^ m.addr` entries. -/
def image (m : Mem) : Image :=
  let entries := (Array.range (2 ^ m.addr)).map fun a => (m.init (BitVec.ofNat m.addr a)).toNat
  let first := entries[0]?.getD 0
  let default := if entries.all (· == first) then first else mostCommon entries
  { entries, default,
    exceptions := (entries.zipIdx.filter (·.1 != default)).map fun (v, a) => (a, v) }

/-- The memory as the module its ports are connected to by `σ` sees it:
its clock renamed through `σ` (`Reg.through`). -/
def through (σ : Binding) (m : Mem) : Mem := { m with clock := σ.clock m.clock }

end Mem

end Tuna
