-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

/-!
# Values

Every T1 value is formally a reference to an instance. Booleans and
integers are references to virtual, immutable instances and are carried
unboxed:

* `std::bool`;
* `std::int`, a signed integer whose range is set by the target (`Target.intBits`);
  every operation that leaves the range aborts;
* the eight modular integer types `std::u8` ... `std::i64`, which wrap
  around. They are bit vectors; the signedness only changes how operations
  read them;
* `std::type` instances, which name a type;
* references to heap objects (structures and arrays). A reference is
  read-write or read-only (`docs/design.md`, section 4.2): writing through a
  read-only one aborts, and whatever is read through it is read-only too.
  The capability belongs to the reference, not to the object, which other
  references may still write; compiled code does not represent it, since the
  analysis rejects programs that could write through a read-only reference.

There is no null value. A *slot* (a field, an array element, a local
variable) may be uninitialized, which is `Slot = Option Value`; values on
the stack are always initialized.

Ported from `XValue.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k

/-- The eight modular integer types. -/
inductive IntKind
  | u8 | u16 | u32 | u64 | i8 | i16 | i32 | i64
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace IntKind

def all : List IntKind := [.u8, .u16, .u32, .u64, .i8, .i16, .i32, .i64]

def width : IntKind → Nat
  | .u8 | .i8 => 8
  | .u16 | .i16 => 16
  | .u32 | .i32 => 32
  | .u64 | .i64 => 64

def signed : IntKind → Bool
  | .i8 | .i16 | .i32 | .i64 => true
  | _ => false

/-- The name of the type without its namespace, which is also the suffix of
its number constants. -/
def name : IntKind → String
  | .u8 => "u8" | .u16 => "u16" | .u32 => "u32" | .u64 => "u64"
  | .i8 => "i8" | .i16 => "i16" | .i32 => "i32" | .i64 => "i64"

def ofName? (s : String) : Option IntKind :=
  all.find? (·.name == s)

def min (k : IntKind) : Int :=
  if k.signed then -(2 ^ (k.width - 1) : Int) else 0

def max (k : IntKind) : Int :=
  if k.signed then 2 ^ (k.width - 1) - 1 else 2 ^ k.width - 1

/-- The kind of twice the width and the same signedness (the result of `*x`). -/
def wide? : IntKind → Option IntKind
  | .u8 => some .u16 | .u16 => some .u32 | .u32 => some .u64
  | .i8 => some .i16 | .i16 => some .i32 | .i32 => some .i64
  | .u64 | .i64 => none

/-- The unsigned kind of the same width. -/
def unsigned : IntKind → IntKind
  | .i8 => .u8 | .i16 => .u16 | .i32 => .u32 | .i64 => .u64
  | k => k

end IntKind

/-- What the semantics depends on about the machine the compiled code will
run on. Interpretation uses the same parameters, so that what is computed
at compile time is what the target would compute. -/
structure Target where
  /-- Width of `std::int`, sign included. -/
  intBits : Nat := 32
  /-- Size and alignment of a reference, in bytes. -/
  ptrBytes : Nat := 4
  ptrAlign : Nat := 4
  /-- Alignment of 32-bit and 64-bit integers. -/
  align32 : Nat := 4
  align64 : Nat := 8
  /-- Whether compiled code may allocate on a garbage-collected heap. -/
  heap : Bool := true
  deriving Repr, Inhabited, DecidableEq

namespace Target

def intMin (t : Target) : Int := -(2 ^ (t.intBits - 1) : Int)
def intMax (t : Target) : Int := 2 ^ (t.intBits - 1) - 1

/-- Whether `n` is a value of `std::int` on this target. -/
def intFits (t : Target) (n : Int) : Bool :=
  t.intMin ≤ n && n ≤ t.intMax

/-- `intFits` as compiled code computes it, with the bounds of the usual
widths as constants: `intMin` and `intMax` compute a power of two, which
every `std::int` operation would otherwise do. -/
def intFitsFast (t : Target) (n : Int) : Bool :=
  if t.intBits = 32 then -2147483648 ≤ n && n ≤ 2147483647
  else if t.intBits = 64 then -9223372036854775808 ≤ n && n ≤ 9223372036854775807
  else t.intMin ≤ n && n ≤ t.intMax

@[csimp] theorem intFits_eq_fast : @intFits = @intFitsFast := by
  funext t n
  simp only [intFits, intFitsFast, intMin, intMax]
  split
  · rename_i h; simp [h]
  · split
    · rename_i h; simp [h]
    · rfl

end Target

/-- The address of an object in the heap. -/
abbrev Addr := Nat

/-- A type, as an index into the type registry. -/
abbrev TypeId := Nat

/-! The fixed indices of the basic types, which every registry starts with. -/
namespace TypeId

def object : TypeId := 0
def bool : TypeId := 1
def int : TypeId := 2
def type : TypeId := 3

/-- `std::u8` to `std::i64` follow, in `IntKind.all` order. -/
def ofKind : IntKind → TypeId
  | .u8 => 4 | .u16 => 5 | .u32 => 6 | .u64 => 7
  | .i8 => 8 | .i16 => 9 | .i32 => 10 | .i64 => 11

/-- The number of basic types. -/
def basicCount : Nat := 12

/-- The kind of a modular type, the inverse of `ofKind`. -/
def kind? (t : TypeId) : Option IntKind :=
  match t with
  | 4 => some .u8 | 5 => some .u16 | 6 => some .u32 | 7 => some .u64
  | 8 => some .i8 | 9 => some .i16 | 10 => some .i32 | 11 => some .i64
  | _ => none

theorem kind?_ofKind (k : IntKind) : kind? (ofKind k) = some k := by
  cases k <;> rfl

end TypeId

/-- A value. -/
inductive Value
  | bool (b : Bool)
  | int (n : Int)
  | word (k : IntKind) (x : BitVec k.width)
  | ref (a : Addr) (ro : Bool)
  | type (t : TypeId)
  deriving DecidableEq, Repr

instance : Inhabited Value := ⟨.bool false⟩

namespace Value

/-- A modular integer from any integer, reduced modulo 2^width. -/
def ofInt (k : IntKind) (n : Int) : Value :=
  .word k (BitVec.ofInt k.width n)

/-- A byte as a `std::u8`, without the reduction `ofInt` computes. -/
def ofByte (b : UInt8) : Value :=
  .word .u8 b.toBitVec

theorem ofByte_eq (b : UInt8) : ofByte b = ofInt .u8 b.toNat := by
  simp [ofByte, ofInt, IntKind.width]

/-- A boolean. Both are constants, so that pushing one allocates nothing. -/
@[inline] def ofBool (b : Bool) : Value := if b then .bool true else .bool false

/-- The value with a read-only capability, if it is a reference. -/
def readonly : Value → Value
  | .ref a _ => .ref a true
  | v => v

/-- The value as seen through a reference whose capability is `ro`: a
reference read through a read-only one is read-only. -/
def through (ro : Bool) (v : Value) : Value :=
  if ro then v.readonly else v

/-- Equality of values, which ignores capabilities: two references to one
object are the same, whatever they allow. -/
def same : Value → Value → Bool
  | .ref a _, .ref b _ => a == b
  | a, b => a == b

/-- The type of a value that is not a reference; references need the heap. -/
def basicType? : Value → Option TypeId
  | .bool _ => some TypeId.bool
  | .int _ => some TypeId.int
  | .word k _ => some (TypeId.ofKind k)
  | .type _ => some TypeId.type
  | .ref .. => none

/-- The integer a modular value stands for, by the signedness of its kind. -/
def wordInt (k : IntKind) (x : BitVec k.width) : Int :=
  if k.signed then x.toInt else x.toNat

/-- Rendering of a value that is not a reference. -/
def basicToString : Value → String
  | .bool b => if b then "true" else "false"
  | .int n => toString n
  | .word k x => toString (wordInt k x)
  | .type t => s!"<type {t}>"
  | .ref a _ => s!"<object {a}>"

end Value

/-- A field, array element or local variable: `none` when uninitialized. -/
abbrev Slot := Option Value

/-- The initial content of a slot declared with type `t`: booleans start
false and integers (`std::int` and the modular types) zero, as compiled code
stores them as machine integers; everything else starts uninitialized. -/
def Slot.init (t : TypeId) : Slot :=
  if t == TypeId.bool then some (.bool false)
  else if t == TypeId.int then some (.int 0)
  else match TypeId.kind? t with
    | some k => some (Value.ofInt k 0)
    | none => none

end T1k
