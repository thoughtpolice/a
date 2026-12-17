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

@[simp] theorem ofFin_toFin (p : Port) : ofFin p.toFin = p := by
  cases p <;> rfl

@[simp] theorem toFin_ofFin : ∀ i : Fin 2, (ofFin i).toFin = i := by
  decide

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

/-- What the code around an instance may do with it: observe its state
through value methods and change it through action methods. Code refers to
a method by its position in one of these lists; names are for printing. -/
structure Interface where
  values : List ValueSig
  actions : List ActionSig
  deriving DecidableEq, Repr

/-- The interface without methods, of an instance that only runs its own
rules, such as a design with no inputs or outputs. -/
def Interface.empty : Interface := ⟨[], []⟩

/-- The clocks of the methods of `I`: of its value methods, then of its
action methods, each once, in that order. -/
def Interface.clocks (I : Interface) : List String :=
  (I.values.map (·.clock) ++ I.actions.map (·.clock)).eraseDups

/-- Whether some method of `I` is on the clock `c`: whether an instance
offering `I` is in the clock domain of `c`, which is what decides whether
the resets of `c` reach an extern (`Module.reset`, `Module.externResets`). -/
def Interface.hasClock (I : Interface) (c : String) : Bool := I.clocks.contains c

/-- The instances a module body can see, each with a name for printing and
the interface it offers. Code refers to an instance by its position,
`Fin S.length`, as it refers to a variable. -/
abbrev Scope := List (String × Interface)

/-- When a reset takes effect. Both kinds are sampled at a tick of the
reset's clock; an asynchronous reset also takes effect between ticks. A
reset reaches the registers that name it and the externs with a method on
its clock, and nothing else. -/
inductive ResetKind where
  | sync
  | async
  deriving DecidableEq, Repr

/-- A reset signal of a design, which belongs to one clock domain. -/
structure ResetDecl where
  name : String
  clock : String
  kind : ResetKind
  deriving DecidableEq, Repr

/-- The declarations of `rdecls` whose resets reach an extern offering
`I`: those on a clock of one of its methods (`Interface.hasClock`), in
declaration order. -/
def Interface.reachingResets (I : Interface) (rdecls : List ResetDecl) : List ResetDecl :=
  rdecls.filter fun d => I.hasClock d.clock

/-- A register, one of the two modules the language provides itself: a
value of type `ty` that rules read and write through two ports
(`Reg.iface`). -/
structure Reg where
  ty : Ty
  /-- The clock at whose ticks the register takes the value written. -/
  clock : String
  /-- The reset signal that puts `init` back, if the register has one. -/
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
order, so port `p`'s methods are at position `p.toFin` (`rd`, `wr`). -/
def iface (r : Reg) : Interface where
  values := [⟨"rd0", .unit, r.ty, r.clock⟩, ⟨"rd1", .unit, r.ty, r.clock⟩]
  actions := [⟨"wr0", r.ty, r.clock⟩, ⟨"wr1", r.ty, r.clock⟩]

/-- The value method reading `r` through port `p`. -/
def rd (r : Reg) (p : Port) : Fin r.iface.values.length := p.toFin

/-- The action method writing `r` through port `p`. -/
def wr (r : Reg) (p : Port) : Fin r.iface.actions.length := p.toFin

/-! The types of a register's methods, stated with `Nat` indices because
`simp` rewrites `xs[i]` for a `Fin` index `i` to `xs[i.val]` first. -/

@[simp] theorem rd_arg (r : Reg) (p : Port) :
    r.iface.values[(r.rd p).val].arg = .unit := by
  cases p <;> rfl

@[simp] theorem rd_ret (r : Reg) (p : Port) :
    r.iface.values[(r.rd p).val].ret = r.ty := by
  cases p <;> rfl

@[simp] theorem wr_arg (r : Reg) (p : Port) :
    r.iface.actions[(r.wr p).val].arg = r.ty := by
  cases p <;> rfl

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
  /-- The clock at whose ticks the memory takes the values written. -/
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
register. -/
def iface (m : Mem) : Interface where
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

/-- `splitWrite` takes apart what `++` puts together. -/
@[simp] theorem splitWrite_append (m : Mem) (a : BitVec m.addr) (d : BitVec m.data) :
    m.splitWrite (a ++ d) = (a, d) := by
  simp [splitWrite, BitVec.extractLsb'_append_eq_left, BitVec.setWidth_append_eq_right]

/-- And `++` puts together what `splitWrite` takes apart: every argument of
a write is an address and data. -/
theorem append_splitWrite (m : Mem) (v : BitVec (m.addr + m.data)) :
    (m.splitWrite v).1 ++ (m.splitWrite v).2 = v := by
  simp only [splitWrite]
  rw [BitVec.setWidth_eq_extractLsb' (by omega)]
  exact BitVec.extractLsb'_append_extractLsb'

/-! The types of a memory's methods, as for a register. -/

@[simp] theorem rd_arg (m : Mem) (p : Port) :
    m.iface.values[(m.rd p).val].arg = .bits m.addr := by
  cases p <;> rfl

@[simp] theorem rd_ret (m : Mem) (p : Port) :
    m.iface.values[(m.rd p).val].ret = .bits m.data := by
  cases p <;> rfl

@[simp] theorem wr_arg (m : Mem) (p : Port) :
    m.iface.actions[(m.wr p).val].arg = .bits (m.addr + m.data) := by
  cases p <;> rfl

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

end Mem

end Tuna
