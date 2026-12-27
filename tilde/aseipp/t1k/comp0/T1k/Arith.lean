-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Value

/-!
# Arithmetic

The arithmetic of `std::int` and of the eight modular integer types,
written once. The bootstrap had one hand-written class per operation and
type (4,500 lines of `Kernel.cs`); here a modular value is a `BitVec` of
its kind's width, and an operation reads it as signed or unsigned according
to the kind.

Modular types wrap around and never abort, except on division by zero:

* `/` and `%` truncate toward zero, `%` takes the sign of the dividend, and
  signed `MIN -1 /` is `MIN` with remainder 0 (the bootstrap aborted here,
  defect 12 in `docs/t1-review.md`);
* `<<` and `>>` take an `int` count; a negative count aborts, a count of at
  least the width gives 0 (or, for `>>` on a signed type, the sign fill);
  `>>` is logical on unsigned types and arithmetic on signed ones;
* `rotl` and `rotr` rotate by the count modulo the width;
* `*x` multiplies into the type of twice the width, `*h` keeps the high
  half of the product, `*hl` pushes the high half and then the low half,
  the low half always unsigned (`u8` for `i8`).

`std::int` computes exactly and aborts when the result leaves the target's
range. Its bitwise operations act on the two's-complement representation of
the target's width, so they never leave the range. Conversions between types
reduce modulo 2^width (sign-extending a signed source first); conversion to
`int` aborts if the value does not fit.
-/

namespace T1k.Arith

/-- Binary operations that return a value of the operands' type. -/
inductive Bin
  | add | sub | mul | div | mod | band | bor | bxor | eqv | min | max
  deriving DecidableEq, Repr, Inhabited

/-- Unary operations that return a value of the operand's type. -/
inductive Un
  | neg | inc | dec | bnot
  deriving DecidableEq, Repr, Inhabited

/-- Comparisons. -/
inductive Cmp
  | lt | le | gt | ge
  deriving DecidableEq, Repr, Inhabited

/-- Shifts and rotations; the count is a `std::int`. -/
inductive Shift
  | shl | shr | rotl | rotr
  deriving DecidableEq, Repr, Inhabited

/-- Bit counts; the result is a `std::int`. -/
inductive Count
  | popcount | clz | ctz
  deriving DecidableEq, Repr, Inhabited

/-- The kernel name of each operation. -/
def Bin.name : Bin → String
  | .add => "+" | .sub => "-" | .mul => "*" | .div => "/" | .mod => "%"
  | .band => "and" | .bor => "or" | .bxor => "xor" | .eqv => "eqv"
  | .min => "min" | .max => "max"

def Un.name : Un → String
  | .neg => "neg" | .inc => "++" | .dec => "--" | .bnot => "not"

def Cmp.name : Cmp → String
  | .lt => "<" | .le => "<=" | .gt => ">" | .ge => ">="

def Shift.name : Shift → String
  | .shl => "<<" | .shr => ">>" | .rotl => "rotl" | .rotr => "rotr"

def Count.name : Count → String
  | .popcount => "popcount" | .clz => "clz" | .ctz => "ctz"

def Bin.all : List Bin := [.add, .sub, .mul, .div, .mod, .band, .bor, .bxor, .eqv, .min, .max]
def Un.all : List Un := [.neg, .inc, .dec, .bnot]
def Cmp.all : List Cmp := [.lt, .le, .gt, .ge]
def Shift.all : List Shift := [.shl, .shr, .rotl, .rotr]
def Count.all : List Count := [.popcount, .clz, .ctz]

def Cmp.eval (c : Cmp) (a b : Int) : Bool :=
  match c with
  | .lt => a < b | .le => a ≤ b | .gt => a > b | .ge => a ≥ b

/-! ## Modular integers -/

section Word

variable (k : IntKind)

/-- The integer a bit vector stands for, by the signedness of the kind. -/
def toInt (x : BitVec k.width) : Int :=
  Value.wordInt k x

def bin (op : Bin) (a b : BitVec k.width) : Except String (BitVec k.width) :=
  match op with
  | .add => .ok (a + b)
  | .sub => .ok (a - b)
  | .mul => .ok (a * b)
  | .div =>
    if b == 0 then .error "division by zero"
    else .ok (if k.signed then a.sdiv b else a / b)
  | .mod =>
    if b == 0 then .error "division by zero"
    else .ok (if k.signed then a.srem b else a % b)
  | .band => .ok (a &&& b)
  | .bor => .ok (a ||| b)
  | .bxor => .ok (a ^^^ b)
  | .eqv => .ok (~~~(a ^^^ b))
  | .min => .ok (if toInt k a ≤ toInt k b then a else b)
  | .max => .ok (if toInt k a ≥ toInt k b then a else b)

def un (op : Un) (a : BitVec k.width) : BitVec k.width :=
  match op with
  | .neg => -a
  | .inc => a + 1
  | .dec => a - 1
  | .bnot => ~~~a

def cmp (op : Cmp) (a b : BitVec k.width) : Bool :=
  op.eval (toInt k a) (toInt k b)

def shift (op : Shift) (a : BitVec k.width) (n : Int) : Except String (BitVec k.width) :=
  match op with
  | .rotl => .ok (a.rotateLeft (n % k.width).toNat)
  | .rotr => .ok (a.rotateRight (n % k.width).toNat)
  | .shl | .shr =>
    if n < 0 then .error "negative shift count"
    else
      let c := n.toNat
      .ok <| match op with
        | .shl => a <<< c
        | _ => if k.signed then a.sshiftRight c else a >>> c

def count (op : Count) (a : BitVec k.width) : Int :=
  let bits := (List.range k.width).map a.getLsbD
  match op with
  | .popcount => bits.countP id
  | .ctz => (bits.takeWhile (!·)).length
  | .clz => (bits.reverse.takeWhile (!·)).length

/-- `*x`: the exact product, in the kind of twice the width. -/
def mulX (a b : BitVec k.width) : Option Value :=
  k.wide?.map fun k' => Value.ofInt k' (toInt k a * toInt k b)

/-- `*h`: the high half of the exact product. -/
def mulH (a b : BitVec k.width) : BitVec k.width :=
  BitVec.ofInt k.width ((toInt k a * toInt k b).fdiv (2 ^ k.width))

/-- `*hl`: the high half, then the low half as an unsigned value. -/
def mulHL (a b : BitVec k.width) : Value × Value :=
  let p := toInt k a * toInt k b
  (Value.ofInt k (p.fdiv (2 ^ k.width)), Value.ofInt k.unsigned p)

/-- Conversion to another modular type. -/
def conv (k' : IntKind) (a : BitVec k.width) : Value :=
  Value.ofInt k' (toInt k a)

/-- Conversion to `std::int`, which must hold the value. -/
def toIntChecked (t : Target) (a : BitVec k.width) : Except String Int :=
  let n := toInt k a
  if t.intFits n then .ok n
  else .error s!"overflow in std::{k.name} -> std::int conversion of {n}"

end Word

/-! ## `std::int` -/

section Int

variable (t : Target)

/-- `n` if it fits the target's `std::int`, an overflow error otherwise. -/
def checked (n : Int) : Except String Int :=
  if t.intFits n then .ok n else .error s!"std::int overflow ({n})"

/-- The bitwise operations of `std::int`, on its two's-complement form. -/
def intBits (f : BitVec t.intBits → BitVec t.intBits → BitVec t.intBits) (a b : Int) : Int :=
  (f (BitVec.ofInt t.intBits a) (BitVec.ofInt t.intBits b)).toInt

def intBin (op : Bin) (a b : Int) : Except String Int :=
  match op with
  | .add => checked t (a + b)
  | .sub => checked t (a - b)
  | .mul => checked t (a * b)
  | .div => if b == 0 then .error "division by zero" else checked t (a.tdiv b)
  | .mod => if b == 0 then .error "division by zero" else checked t (a.tmod b)
  | .band => .ok (intBits t (· &&& ·) a b)
  | .bor => .ok (intBits t (· ||| ·) a b)
  | .bxor => .ok (intBits t (· ^^^ ·) a b)
  | .eqv => .ok (intBits t (fun x y => ~~~(x ^^^ y)) a b)
  | .min => .ok (Min.min a b)
  | .max => .ok (Max.max a b)

def intUn (op : Un) (a : Int) : Except String Int :=
  match op with
  | .neg => checked t (-a)
  | .inc => checked t (a + 1)
  | .dec => checked t (a - 1)
  | .bnot => .ok (intBits t (fun x _ => ~~~x) a 0)

/-- `<<` and `>>` on `std::int`: `<<` aborts on overflow, `>>` is
arithmetic. Rotations are not defined on `std::int`. -/
def intShift (op : Shift) (a n : Int) : Except String Int :=
  if n < 0 then .error "negative shift count"
  else match op with
    | .shl =>
      if a == 0 then .ok 0
      else if n ≥ t.intBits then .error "std::int overflow (shift)"
      else checked t (a * 2 ^ n.toNat)
    | .shr =>
      if n ≥ t.intBits then .ok (if a < 0 then -1 else 0)
      else .ok (a.fdiv (2 ^ n.toNat))
    | .rotl | .rotr => .error "rotation of std::int"

end Int

end T1k.Arith
