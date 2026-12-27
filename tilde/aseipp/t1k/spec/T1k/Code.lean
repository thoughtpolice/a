-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Arith
import T1k.Dispatch
import T1k.Value

/-!
# Code

Functions are made of a handful of opcodes, those of the specification:

* `call name`, a call through dispatch;
* `const v`, push a value;
* `getLocal`, `putLocal` and `refLocal` (a local variable or instance), and
  their indexed forms over a local array, whose index is popped and checked;
  `viewLocal` makes an array instance a view of a local array (`x*`);
* `jump`, `jumpIf`, `jumpIfNot` (the jump opcodes; targets are absolute
  opcode indices) and `ret`;

plus `prim p`, which runs a primitive. Primitives are first-order data:
each is a constructor of `Prim`, and their meaning is `T1k.Machine`'s. That
includes what the bootstrap wrote as C# closures (the interpreter loop, the
continuation after a parameter list, the locals of automatic contexts), so
a frame is always plain data.

A **builder** accumulates the code of one function. It keeps the
control-flow stack of the specification: an *origin* is a forward jump
waiting for its target, a *destination* a target waiting for a backward
jump. Every jump added as an origin stays unresolved until an origin naming
it is resolved, and a builder with unresolved jumps or a non-empty
control-flow stack cannot be finished. Locals are declared on the builder,
and their *accessors* (the names `x`, `->x`, `x&`, ...) map to the opcodes
they compile to.

Ported from `Opcode.cs` and `FunctionBuilder.cs` of the T1 bootstrap
(© 2019 Thomas Pornin, MIT; see `LICENSE-T1.md`).
-/

namespace T1k

/-- The interpreter-facing natives, called by name from the kernel. -/
inductive Native
  | nextToken | pushbackToken | completeName | parseConstant
  | literal | compileCall | interpretName | runInterpreter
  | forward | resolve | mark | backward
  | csRoll | csPick | csDrop | compileRet
  | colon | semicolon
  | declareLocal | doLocal
  | startStruct | endStruct | addStructElement | addStructExtend
  | setNamespace | importNamespace | addAlias | exportName
  | findType | typeNamed
  | addExtern
  | isCompiling | addEntry
  | depth | debugStack
  deriving Inhabited, Repr, DecidableEq

/-- Primitives. Constructors with arguments are specialised at registration
time: accessors know their owner type and offset, arithmetic its operand
type. -/
inductive Prim
  -- Stack shuffles and reference equality.
  | dup | drop | swap | over | rot | nrot | pick | roll
  | eq | ne
  -- Booleans.
  | bnot | band | bor | bxor | beqv
  -- `std::int`.
  | intBin (op : Arith.Bin) | intUn (op : Arith.Un) | intCmp (op : Arith.Cmp)
  | intShift (op : Arith.Shift) | intDivMod
  -- Modular integers.
  | wordBin (k : IntKind) (op : Arith.Bin) | wordUn (k : IntKind) (op : Arith.Un)
  | wordCmp (k : IntKind) (op : Arith.Cmp) | wordShift (k : IntKind) (op : Arith.Shift)
  | wordCount (k : IntKind) (op : Arith.Count) | wordDivMod (k : IntKind)
  | mulX (k : IntKind) | mulHL (k : IntKind)
  /-- Conversion; `none` is `std::int`. -/
  | conv (src dst : Option IntKind)
  -- Types and instances.
  /-- The function named after a type, which pushes it. -/
  | pushType (t : TypeId)
  | new | arrayType (embedded : Bool) | subtype | closeType
  -- Structure accessors: the owner type, then the index of the field, of the
  -- embedded instance, or of the embedded array.
  | fieldGet (owner : TypeId) (off : Nat) | fieldPut (owner : TypeId) (off : Nat)
  | fieldClear (owner : TypeId) (off : Nat) (init : Slot) | fieldTest (owner : TypeId) (off : Nat)
  | embedRef (owner : TypeId) (off : Nat)
  | fieldsGet (owner : TypeId) (arr : Nat) | fieldsPut (owner : TypeId) (arr : Nat)
  | fieldsClear (owner : TypeId) (arr : Nat) (init : Slot)
  | fieldsTest (owner : TypeId) (arr : Nat)
  | embedsRef (owner : TypeId) (arr : Nat)
  /-- `x*`: makes an array instance a view of an embedded array. -/
  | arrayView (owner : TypeId) (arr : Nat) (aty : TypeId)
  -- Array accessors, by array type.
  | arrMake (t : TypeId) | arrSub (t : TypeId) | arrCopy (t : TypeId)
  | arrIsInit (t : TypeId) | arrLength (t : TypeId) | arrGet (t : TypeId) | arrPut (t : TypeId)
  | arrClear (t : TypeId) | arrIsEltInit (t : TypeId) | arrRef (t : TypeId)
  -- Strings, errors and output.
  | strConcat | fail | print | println | toString | typeOf | isSubtype
  /-- A read-only reference to the same object (`docs/design.md`, 4.2). -/
  | readonly
  /-- The same, checked by the analysis to be the object's only reference
  (`docs/design.md`, 4.4). -/
  | freeze
  /-- Copies the elements of structure `t` from one instance over another's
  (`docs/design.md`, 4.3). -/
  | copy (t : TypeId)
  -- Arenas (`docs/design.md`, 4.1): the arena type of a capacity, an
  -- instance in an arena, and `make` in an arena for array type `t`.
  | arenaType | newIn | arrMakeIn (t : TypeId)
  -- The ports and suspension (`docs/design.md`, section 6.3).
  | readByte | atEof | writeByte | yield
  -- Standard error, and the end of the program with a status.
  | writeErrorByte | exit
  /-- A C function declared with `extern`, by its index in
  `Machine.externs`, taking `arity` values. -/
  | callExtern (i : Nat) (arity : Nat)
  -- Locals of automatic contexts. They outlive each run of their context's
  -- code, so they live in heap chunks: one slot for a variable, one slot per
  -- element for an array.
  | slotGet (c : Addr) (name : String) | slotPut (c : Addr) (ty : TypeId)
  | chunkGet (c : Addr) (name : String) | chunkPut (c : Addr) (ty : TypeId)
  | chunkView (c : Addr) (aty : TypeId)
  -- The interpreter.
  /-- One step of the interpreter loop of builder `level`, which stops at
  token `stop` (`none`: at the end of the source). -/
  | interpStep (level : Nat) (stop : Option String)
  /-- After a nested interpreter: pops its stack into an array. -/
  | nestedDone
  /-- After the parameter list of `:`: starts building the function. -/
  | startFunction (name : String) (immediate exported : Bool)
  /-- The natives that make up the rest of the kernel ABI, by name. -/
  | native (n : Native)
  deriving Inhabited, Repr

namespace Prim

/-- The structure whose element a primitive accesses, for an accessor. -/
def accessorOwner? : Prim → Option TypeId
  | .fieldGet t _ | .fieldPut t _ | .fieldClear t _ _ | .fieldTest t _ | .embedRef t _
  | .fieldsGet t _ | .fieldsPut t _ | .fieldsClear t _ _ | .fieldsTest t _ | .embedsRef t _
  | .arrayView t _ _ => some t
  | _ => none

end Prim

inductive Op
  /-- A call through dispatch. `id` is the name's index in the machine that
  built the code (`M.callOp`), which keeps its dispatch cache by it; nothing
  else looks at it. -/
  | call (name : String) (id : Nat)
  | const (v : Value)
  | getLocal (i : Nat)
  /-- Writes local `i`, whose declared type is `ty` (`std::object` if untyped). -/
  | putLocal (i : Nat) (ty : TypeId)
  /-- Reads element (popped index) of local array `a`. -/
  | getLocalIdx (a : Nat)
  | putLocalIdx (a : Nat) (ty : TypeId)
  | refLocal (i : Nat)
  /-- A reference to an instance of local instance array `a`, by popped index. -/
  | refLocalIdx (a : Nat)
  /-- `x*` on local array `a`, viewed as array type `aty`. -/
  | viewLocal (a : Nat) (aty : TypeId)
  | jump (target : Nat)
  | jumpIf (target : Nat)
  | jumpIfNot (target : Nat)
  | ret
  | prim (p : Prim)
  /-- A direct call of a known function, without dispatch. -/
  | callFn (f : FnId)
  deriving Inhabited, Repr

namespace Op

/-- Whether execution may continue with the next opcode, given the opcode's
own index. -/
def mayFallThrough (i : Nat) : Op → Bool
  | .ret => false
  | .jump t => t == i + 1
  | _ => true

def setTarget (t : Nat) : Op → Option Op
  | .jump _ => some (.jump t)
  | .jumpIf _ => some (.jumpIf t)
  | .jumpIfNot _ => some (.jumpIfNot t)
  | _ => none

end Op

/-- A local array: `len` elements of type `elem`, values or instances. -/
structure LocalArray where
  /-- Its name, for messages. -/
  name : String
  len : Nat
  elem : TypeId
  embedded : Bool
  deriving Inhabited, Repr, DecidableEq

/-- A built function. -/
structure Code where
  name : String
  ops : Array Op
  /-- Declared type of each local variable, which gives its initial value. -/
  localTypes : Array TypeId := #[]
  /-- The local arrays, created when the function is entered. -/
  arrays : Array LocalArray := #[]
  /-- Type of each local instance, created when the function is entered. -/
  embedTypes : Array TypeId := #[]
  deriving Inhabited, Repr

inductive Fn
  | code (c : Code)
  | prim (name : String) (p : Prim)
  deriving Inhabited, Repr

def Fn.name : Fn → String
  | .code c => c.name
  | .prim n _ => n

/-- An entry of the control-flow stack. -/
inductive Cf
  | orig (op : Nat)
  | dest (op : Nat)
  deriving DecidableEq, Repr, Inhabited

/-- What `;` registers when it finishes a function. -/
structure Header where
  name : String
  params : Array TypeId
  immediate : Bool
  exported : Bool
  deriving Inhabited, Repr

structure Builder where
  /-- Automatic builders run their code as soon as it is complete. -/
  auto : Bool
  name : String
  code : Array Op := #[]
  cf : Array Cf := #[]
  /-- Jumps added as origins and not resolved yet. -/
  unresolved : Array Nat := #[]
  /-- Accessor names of the locals, and the opcode each compiles to. -/
  locals : Array (String × Op) := #[]
  localTypes : Array TypeId := #[]
  arrays : Array LocalArray := #[]
  embedTypes : Array TypeId := #[]
  /-- Whether a jump targets the end of the code, which then needs a `ret`. -/
  jumpToEnd : Bool := false
  /-- For a nested automatic builder: the builder (by index on the builder
  stack) whose locals it can also use. -/
  parent : Option Nat := none
  header : Option Header := none
  deriving Inhabited, Repr

namespace Builder

def isEmpty (b : Builder) : Bool := b.code.isEmpty && b.cf.isEmpty

def append (b : Builder) (op : Op) : Builder :=
  { b with code := b.code.push op, jumpToEnd := false }

/-- Adds a forward jump (with a placeholder target) and pushes it as an origin. -/
def ahead (b : Builder) (op : Op) : Builder :=
  let i := b.code.size
  { b.append op with cf := b.cf.push (.orig i), unresolved := b.unresolved.push i }

/-- Pushes the next opcode's index as a destination. -/
def mark (b : Builder) : Builder :=
  { b with cf := b.cf.push (.dest b.code.size) }

def popCf (b : Builder) : Except String (Builder × Cf) :=
  match b.cf.back? with
  | some c => .ok ({ b with cf := b.cf.pop }, c)
  | none => .error "control-flow stack underflow"

/-- Pops an origin and resolves its jump to the next opcode. -/
def resolve (b : Builder) : Except String Builder := do
  let (b, c) ← b.popCf
  let .orig i := c | throw "control-flow stack: expected an origin, found a destination"
  unless b.unresolved.contains i do throw "jump resolved twice"
  let some op := b.code[i]? >>= (Op.setTarget b.code.size) | throw "origin is not a jump"
  return { b with code := b.code.set! i op, unresolved := b.unresolved.erase i, jumpToEnd := true }

/-- Pops a destination and adds a backward jump to it. -/
def again (b : Builder) (mk : Nat → Op) : Except String Builder := do
  let (b, c) ← b.popCf
  let .dest t := c | throw "control-flow stack: expected a destination, found an origin"
  return b.append (mk t)

/-- Moves the entry at depth `n` to the top (depth 0 is the top). -/
def csRoll (b : Builder) (n : Nat) : Except String Builder :=
  if n ≥ b.cf.size then .error "control-flow stack underflow"
  else
    let j := b.cf.size - 1 - n
    .ok { b with cf := (b.cf.eraseIdx! j).push b.cf[j]! }

/-- Pushes a copy of the entry at depth `n`. -/
def csPick (b : Builder) (n : Nat) : Except String Builder :=
  if n ≥ b.cf.size then .error "control-flow stack underflow"
  else .ok { b with cf := b.cf.push b.cf[b.cf.size - 1 - n]! }

def csDrop (b : Builder) : Except String Builder := do
  return (← b.popCf).1

/-- The accessor of a local name in this builder. -/
def local? (b : Builder) (n : String) : Option Op :=
  b.locals.find? (·.1 == n) |>.map (·.2)

/-- The code with its final `ret`, checking that every control structure is
closed. -/
def finalCode (b : Builder) : Except String (Array Op) := do
  unless b.cf.isEmpty do throw s!"cannot finish {b.name}: unclosed control structure"
  unless b.unresolved.isEmpty do throw s!"cannot finish {b.name}: unresolved jump"
  let needsRet := b.jumpToEnd || match b.code.back? with
    | some op => op.mayFallThrough (b.code.size - 1)
    | none => true
  return if needsRet then b.code.push .ret else b.code

/-- Finishes a function builder. -/
def finish (b : Builder) : Except String Code := do
  return { name := b.name, ops := ← b.finalCode, localTypes := b.localTypes,
           arrays := b.arrays, embedTypes := b.embedTypes }

/-- Takes the complete code out of an automatic builder, which keeps its
locals and starts over empty; `none` while the code is empty or a control
structure is open. -/
def takeAuto (b : Builder) : Option (Code × Builder) :=
  if b.code.isEmpty || !b.cf.isEmpty || !b.unresolved.isEmpty then none
  else match b.finalCode with
    | .ok ops => some ({ name := b.name, ops }, { b with code := #[], jumpToEnd := false })
    | .error _ => none

end Builder

end T1k
