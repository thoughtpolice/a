-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import Std.Data.HashMap
import T1k.Code
import T1k.Heap
import T1k.Lexer
import T1k.Name

/-!
# The machine

The state of a T1 interpreter, and the meaning of every run-time primitive.
The interpreter itself (`T1k.Interp`) adds the primitives that read source
code and build functions, and the transition function `step`.

The state is first-order data: the data stack (with *marks* delimiting the
private stacks of nested interpreters), the frames of the functions being
run, the heap, the type and function registries, the export lists, the
interpreter's own state (source streams, function builders, current
namespace and aliases) and the output not yet flushed.

A frame holds its code, its instruction pointer and its locals: variables,
local arrays (as heap chunks, so that `x*` can view them) and local
instances. Calling a function pushes a frame; nothing in this module calls
a function directly, so `step` stays a plain, non-recursive function. When
a primitive has to call something (the interpreter running an immediate
function), it pushes a frame that does.

Ported from `CPU.cs` and the run-time part of `Kernel.cs` of the T1
bootstrap (© 2019 Thomas Pornin, MIT; see `LICENSE-T1.md`).
-/

namespace T1k

/-- An alias: the name a raw name stands for, `none` when two imports
collided (the specification's *invalid-name*), and whether it was defined
explicitly with `alias` rather than imported. -/
structure Alias where
  dest : Option String
  explicit : Bool
  deriving Inhabited, Repr

structure Interp where
  /-- Source streams, the current one first. -/
  sources : List Lexer := []
  /-- Tokens pushed back, read again before the source. -/
  pushback : List Token := []
  /-- Position of the last token read, for messages. -/
  pos : Pos := {}
  file : String := ""
  /-- The function builders, the current one last. -/
  builders : Array Builder := #[]
  ns : String := "def"
  aliases : Std.HashMap String Alias := {}
  /-- The namespaces imported into the current one: a name they export
  later becomes an alias at once. -/
  imports : Array String := #[]
  /-- Structures being defined, innermost first. -/
  structs : List TypeId := []
  deriving Inhabited

structure Frame where
  name : String
  ops : Array Op
  ip : Nat := 0
  locals : Array Slot := #[]
  arrays : Array Addr := #[]
  /-- The local arrays' names, for messages. -/
  arrayNames : Array String := #[]
  embeds : Array Addr := #[]
  deriving Inhabited

/-- A C function that compiled code may call (`extern`). -/
structure Extern where
  name : String
  params : Array TypeId
  /-- Restricted types only: C cannot say which region an object is in. -/
  results : Array TypeId
  cname : String
  deriving Inhabited, Repr

structure Machine where
  target : Target := {}
  types : Types := Types.init
  heap : Heap := {}
  fns : Array Fn := #[]
  registry : Registry := {}
  /-- Export list of each namespace, in the order names were exported. -/
  exports : Std.HashMap String (Array String) := {}
  stack : Array Value := #[]
  /-- Base of each nested stack, innermost first. -/
  marks : List Nat := []
  frames : Array Frame := #[]
  interp : Interp := {}
  /-- Output not flushed yet. -/
  out : ByteArray := .empty
  /-- Warnings not shown yet (on standard error). -/
  warnings : ByteArray := .empty
  /-- The input port: bytes supplied so far, how many were read, and whether
  the host has said no more will come. -/
  input : ByteArray := .empty
  inPos : Nat := 0
  inEnd : Bool := false
  /-- Set by a step that could not proceed for lack of input: the machine
  is as it was before that step, which runs again once input is supplied. -/
  waiting : Bool := false
  externs : Array Extern := #[]
  /-- Whether the script is interpreted to be compiled, which `compiling?`
  tells it. -/
  compiling : Bool := false
  /-- The entry points the script declared (`start`), by full name. -/
  entryPoints : Array String := #[]
  /-- `(std::u8 std::array)` and `(std::object std::array)`. -/
  strType : TypeId := 0
  objArrayType : TypeId := 0
  deriving Inhabited

/-- Machine operations: errors over state. A failed operation's machine is
not used, except to say where it stopped: the token it read last, or the
one the lexer could not read (`Machine.step`). -/
abbrev M := ExceptT String (StateM Machine)

namespace M

def fail {α : Type} (msg : String) : M α := throw msg

def liftE {α : Type} (x : Except String α) : M α :=
  match x with
  | .ok a => pure a
  | .error e => throw e

/-! ## The stack -/

def base : M Nat := do
  return (← get).marks.head?.getD 0

/-- Depth of the current (innermost) stack. -/
def depth : M Nat := do
  return (← get).stack.size - (← base)

def push (v : Value) : M Unit :=
  modify fun m => { m with stack := m.stack.push v }

def pop : M Value := do
  if (← depth) == 0 then fail "stack underflow"
  let m ← get
  let v := m.stack.back!
  set { m with stack := m.stack.pop }
  return v

/-- The value at depth `n` (0 is the top). -/
def peek (n : Nat) : M Value := do
  if n ≥ (← depth) then fail "stack underflow"
  let m ← get
  return m.stack[m.stack.size - 1 - n]!

/-- Moves the value at depth `n` to the top. -/
def roll (n : Nat) : M Unit := do
  if n ≥ (← depth) then fail "stack underflow"
  modify fun m =>
    let j := m.stack.size - 1 - n
    { m with stack := (m.stack.eraseIdx! j).push m.stack[j]! }

/-- Starts a private stack (for a nested interpreter). -/
def pushMark : M Unit :=
  modify fun m => { m with marks := m.stack.size :: m.marks }

/-- Ends the innermost private stack and returns its contents, bottom first. -/
def popMark : M (Array Value) := do
  let m ← get
  match m.marks with
  | b :: rest =>
    set { m with stack := m.stack.extract 0 b, marks := rest }
    return m.stack.extract b m.stack.size
  | [] => fail "no nested stack to end"

/-! ## Values -/

def typeOf (v : Value) : M TypeId := do
  liftE ((← get).heap.valueType v)

def isSubtype (a b : TypeId) : M Bool := do
  return (← get).types.isSubtype a b

def typeName (t : TypeId) : M String := do
  return (← get).types.name t

def popBool : M Bool := do
  match ← pop with
  | .bool b => return b
  | v => fail s!"expected a std::bool, got a {← typeName (← typeOf v)}"

def popInt : M Int := do
  match ← pop with
  | .int n => return n
  | v => fail s!"expected a std::int, got a {← typeName (← typeOf v)}"

def popWord (k : IntKind) : M (BitVec k.width) := do
  match ← pop with
  | .word k' x =>
    if h : k' = k then return h ▸ x
    else fail s!"expected a std::{k.name}, got a std::{k'.name}"
  | v => fail s!"expected a std::{k.name}, got a {← typeName (← typeOf v)}"

def popRef : M Addr := do
  match ← pop with
  | .ref a => return a
  | v => fail s!"expected an object, got a {← typeName (← typeOf v)}"

def popType : M TypeId := do
  match ← pop with
  | .type t => return t
  | v => fail s!"expected a std::type, got a {← typeName (← typeOf v)}"

def getHeap : M Heap := do return (← get).heap

def setHeap (h : Heap) : M Unit := modify fun m => { m with heap := h }

def heapE {α : Type} (f : Heap → Except String (Heap × α)) : M α := do
  let (h, a) ← liftE (f (← getHeap))
  setHeap h
  return a

def heapU (f : Heap → Except String Heap) : M Unit := do
  setHeap (← liftE (f (← getHeap)))

def alloc (o : Obj) : M Addr := do
  let (h, a) := (← getHeap).alloc o
  setHeap h
  return a

/-- A new string object. -/
def newString (b : ByteArray) : M Value := do
  let m ← get
  let (h, a) := m.heap.allocBytes m.strType b
  set { m with heap := h }
  return .ref a

def popBytes : M ByteArray := do
  let a ← popRef
  liftE ((← getHeap).readBytes a)

def popString : M String := do
  let b ← popBytes
  match String.fromUTF8? b with
  | some s => return s
  | none => fail "string is not valid UTF-8"

/-- An array of objects, as nested interpreters return. -/
def newObjectArray (vs : Array Value) : M Value := do
  let c ← alloc (.chunk (vs.map some))
  let m ← get
  let a ← alloc (.array m.objArrayType (some { chunk := c, off := 0, len := vs.size }))
  return .ref a

/-- The elements of an initialized array, all initialized. -/
def arrayValues (a : Addr) : M (Array Value) := do
  let h ← getHeap
  match ← liftE (h.get a) with
  | .array _ (some v) =>
    let slots ← liftE (h.viewSlots v)
    slots.mapM fun
      | some x => pure x
      | none => fail "uninitialized array element"
  | _ => fail "expected an initialized array"

/-- How `print` shows a value. -/
def render (v : Value) : M ByteArray := do
  match v with
  | .ref a =>
    let m ← get
    match ← liftE (m.heap.get a) with
    | .array t view =>
      if t == m.strType && view.isSome then liftE (m.heap.readBytes a)
      else
        let len := view.map (·.len) |>.getD 0
        return s!"<{m.types.name t} {if view.isSome then s!"length {len}" else "uninitialized"}>".toUTF8
    | .struct t .. => return s!"<{m.types.name t}>".toUTF8
    | .chunk _ => return "<chunk>".toUTF8
  | .type t => return (← typeName t).toUTF8
  | v => return v.basicToString.toUTF8

/-- A warning about the source being interpreted, at the last token read. -/
def warn (msg : String) : M Unit :=
  modify fun m => { m with warnings := m.warnings ++
    s!"{m.interp.file}:{m.interp.pos}: warning: {msg}\n".toUTF8 }

def emit (b : ByteArray) : M Unit :=
  modify fun m => { m with out := m.out ++ b }

/-! ## Registries -/

/-- Adds a function to the table and registers it. -/
def register (name : String) (params : Array TypeId) (fn : Fn) (immediate := false) : M FnId := do
  let m ← get
  let f := m.fns.size
  let r ← liftE (m.registry.register m.types name { types := params, fn := f, immediate })
  set { m with fns := m.fns.push fn, registry := r }
  return f

def registerPrim (name : String) (params : Array TypeId) (p : Prim) : M Unit := do
  discard <| register name params (.prim name p)

/-- The alias an import gives a qualified name: its raw name, unless an
explicit alias holds it; two imports giving different names make it
ambiguous. -/
def importAlias (q : String) : M Unit := do
  let raw := Name.raw q
  let i := (← get).interp
  match i.aliases[raw]? with
  | none =>
    modify fun m => { m with interp := { i with aliases := i.aliases.insert raw { dest := some q, explicit := false } } }
  | some a =>
    unless a.dest == some q || a.explicit do
      modify fun m => { m with interp := { i with aliases := i.aliases.insert raw { a with dest := none } } }

/-- Adds a qualified name to the export list of its namespace. -/
def exportName (name : String) : M Unit := do
  let some ns := Name.namespace? name | fail s!"cannot export unqualified name {name}"
  let m ← get
  let el := m.exports.getD ns #[]
  unless el.contains name do
    set { m with exports := m.exports.insert ns (el.push name) }
    -- Imports are live: a namespace importing ns sees the name now.
    if m.interp.imports.contains ns then importAlias name

/-- The type of a name, created (named, not yet defined) if new, with its
type function: a function of the same name that pushes the type. -/
def typeNamed (name : String) : M TypeId := do
  let m ← get
  let (ts, t, fresh) := m.types.lookupOrCreate name
  set { m with types := ts }
  if fresh then registerPrim name #[] (.pushType t)
  return t

/-- Registers the accessors of array type `t`, of element type `elem`. They
are all named in `std` and exported, so every namespace sees them. -/
def registerArrayAccessors (t elem : TypeId) (embedded : Bool) : M Unit := do
  let int := TypeId.int
  let acc (n : String) (params : Array TypeId) (p : Prim) : M Unit := do
    registerPrim ("std::" ++ n) params p
    exportName ("std::" ++ n)
  acc "make" #[int, t] (.arrMake t)
  acc "sub" #[int, int, t, t] (.arrSub t)
  acc "subself" #[int, int, t] (.arrSubSelf t)
  acc "init?" #[t] (.arrIsInit t)
  acc "length" #[t] (.arrLength t)
  if embedded then
    acc "@&" #[int, t] (.arrRef t)
  else
    acc "@" #[int, t] (.arrGet t)
    acc "->@" #[elem, int, t] (.arrPut t)
    acc "Z->@" #[int, t] (.arrClear t)
    acc "@?" #[int, t] (.arrIsEltInit t)

/-- The array type of an element type, created with its accessors (and its
type function under its name) if new. -/
def arrayType (elem : TypeId) (embedded : Bool) : M TypeId := do
  let m ← get
  let (ts, t, fresh) ← liftE (m.types.arrayOf elem embedded)
  set { m with types := ts }
  if fresh then
    registerPrim (ts.name t) #[] (.pushType t)
    registerArrayAccessors t elem embedded
  return t

/-- Registers the accessors of a structure that just closed. -/
def registerStructAccessors (t : TypeId) : M Unit := do
  let info := (← get).types.get t
  let int := TypeId.int
  for e in info.elts do
    let deco (pre suf : String) := e.accessor pre suf
    match e.kind with
    | .field ft =>
      registerPrim (deco "" "") #[t] (.fieldGet t e.off)
      registerPrim (deco "->" "") #[ft, t] (.fieldPut t e.off)
      registerPrim (deco "Z->" "") #[t] (.fieldClear t e.off (Slot.init ft))
      registerPrim (deco "" "?") #[t] (.fieldTest t e.off)
    | .embed _ _ =>
      registerPrim (deco "" "&") #[t] (.embedRef t e.off)
    | .fields _ ft =>
      registerPrim (deco "" "@") #[int, t] (.fieldsGet t e.off)
      registerPrim (deco "->" "@") #[ft, int, t] (.fieldsPut t e.off)
      registerPrim (deco "Z->" "@") #[int, t] (.fieldsClear t e.off (Slot.init ft))
      registerPrim (deco "" "@?") #[int, t] (.fieldsTest t e.off)
      let aty ← arrayType ft false
      registerPrim (deco "" "*") #[aty, t] (.arrayView t e.off aty)
    | .embeds _ et =>
      registerPrim (deco "" "@&") #[int, t] (.embedsRef t e.off)
      let aty ← arrayType et true
      registerPrim (deco "" "*") #[aty, t] (.arrayView t e.off aty)

/-- Closes a type (and what it embeds), registering accessors. -/
def closeType (t : TypeId) : M Unit := do
  let m ← get
  if (m.types.get t).state == .closed then return
  let (ts, closed) ← liftE (m.types.close t)
  set { m with types := ts }
  for c in closed do registerStructAccessors c

/-- A new instance of a type, closing it first. -/
def instantiate (t : TypeId) : M Addr := do
  closeType t
  let ts := (← get).types
  heapE fun h => Heap.newInstance ts h t

/-! ## Frames -/

def topFrame : M Frame := do
  match (← get).frames.back? with
  | some f => return f
  | none => fail "no frame"

def setTopFrame (f : Frame) : M Unit :=
  modify fun m => { m with frames := m.frames.pop.push f }

/-- Enters a function of code: a new frame with fresh locals. -/
def enterCode (c : Code) : M Unit := do
  let mut arrays : Array Addr := #[]
  for la in c.arrays do
    let slots ← if la.embedded then
        (List.range la.len).toArray.mapM fun _ => do return some (.ref (← instantiate la.elem))
      else pure (Array.replicate la.len (Slot.init la.elem))
    arrays := arrays.push (← alloc (.chunk slots))
  let embeds ← c.embedTypes.mapM instantiate
  let f : Frame := { name := c.name, ops := c.ops, locals := c.localTypes.map Slot.init, arrays,
                     arrayNames := c.arrays.map (·.name), embeds }
  modify fun m => { m with frames := m.frames.push f }

/-- Arranges for a function to run next: its frame for code, a frame that
runs it for a primitive. -/
def invoke (f : FnId) : M Unit := do
  match (← get).fns[f]? with
  | some (.code c) => enterCode c
  | some (.prim n _) =>
    let fr : Frame := { name := n, ops := #[.callFn f, .ret] }
    modify fun m => { m with frames := m.frames.push fr }
  | none => fail s!"invalid function {f}"

/-- Resolves a call through dispatch. -/
def resolve (name : String) : M FnId := do
  let m ← get
  let regs := m.registry.get name
  let n := Nat.min (Dispatch.maxArity regs) (← depth)
  let mut tys : Array TypeId := #[]
  for i in [0:n] do
    tys := tys.push (← typeOf (← peek (n - 1 - i)))
  liftE (Dispatch.resolve m.types name regs tys)

/-! ## Run-time primitives -/

def needsWrite (v : Value) (ty : TypeId) (what : String) : M Unit := do
  if ty == TypeId.object then return
  let vt ← typeOf v
  unless ← isSubtype vt ty do
    fail s!"cannot write a {← typeName vt} into {what} of type {← typeName ty}"

/-- The name of a structure element, for messages. -/
def eltName (owner : TypeId) (off : Nat) (array : Bool) : M String := do
  return (← get).types.eltName owner off array

def parts (owner : TypeId) : M Heap.Parts := do
  let a ← popRef
  let m ← get
  liftE (m.heap.structOf m.types a owner)

def setFields (p : Heap.Parts) (fields : Array Slot) : M Unit := do
  let h ← getHeap
  match ← liftE (h.get p.addr) with
  | .struct t _ e arr => setHeap (h.set p.addr (.struct t fields e arr))
  | _ => fail "not a structure"

def chunkAt (c : Addr) : M (Array Slot) := do liftE ((← getHeap).chunkSlots c)

def chunkIndex (c : Addr) (i : Int) : M Nat := do
  let s ← chunkAt c
  if 0 ≤ i && i < s.size then return i.toNat
  else fail s!"index {i} out of bounds (length {s.size})"

def chunkSet (c : Addr) (j : Nat) (x : Slot) : M Unit := do
  let s ← chunkAt c
  setHeap ((← getHeap).set c (.chunk (s.set! j x)))

/-- The array instance (and its view) holding the elements of array type
`t` in the object on top of the stack. -/
def popArray (t : TypeId) : M (Addr × Option View) := do
  let a ← popRef
  let m ← get
  liftE (m.heap.arrayOf m.types a t)

def elemType (t : TypeId) : M TypeId := do
  match ((← get).types.get t).kind with
  | .array e _ => return e
  | _ => fail "not an array type"

def readSlot (s : Slot) (what : String) : M Value :=
  match s with
  | some v => pure v
  | none => fail s!"reading uninitialized {what}"

/-- Runs a run-time primitive; the interpreter primitives are `T1k.Interp`'s. -/
def runtime (p : Prim) : M Unit := do
  let t := (← get).target
  match p with
  | .dup => push (← peek 0)
  | .drop => discard pop
  | .swap => roll 1
  | .over => push (← peek 1)
  | .rot => roll 2
  | .nrot => do roll 2; roll 2
  | .pick => do
    let n ← popInt
    if n < 0 then fail "negative pick depth"
    push (← peek n.toNat)
  | .roll => do
    let n ← popInt
    if n < 0 then fail "negative roll depth"
    roll n.toNat
  | .eq => do let b ← pop; let a ← pop; push (.bool (a == b))
  | .ne => do let b ← pop; let a ← pop; push (.bool (a != b))
  | .bnot => do push (.bool !(← popBool))
  | .band => do let b ← popBool; let a ← popBool; push (.bool (a && b))
  | .bor => do let b ← popBool; let a ← popBool; push (.bool (a || b))
  | .bxor => do let b ← popBool; let a ← popBool; push (.bool (a != b))
  | .beqv => do let b ← popBool; let a ← popBool; push (.bool (a == b))
  | .intBin op => do
    let b ← popInt; let a ← popInt
    push (.int (← liftE (Arith.intBin t op a b)))
  | .intUn op => do push (.int (← liftE (Arith.intUn t op (← popInt))))
  | .intCmp op => do let b ← popInt; let a ← popInt; push (.bool (op.eval a b))
  | .intShift op => do
    let n ← popInt; let a ← popInt
    push (.int (← liftE (Arith.intShift t op a n)))
  | .intDivMod => do
    let b ← popInt; let a ← popInt
    push (.int (← liftE (Arith.intBin t .div a b)))
    push (.int (← liftE (Arith.intBin t .mod a b)))
  | .wordBin k op => do
    let b ← popWord k; let a ← popWord k
    push (.word k (← liftE (Arith.bin k op a b)))
  | .wordUn k op => do push (.word k (Arith.un k op (← popWord k)))
  | .wordCmp k op => do let b ← popWord k; let a ← popWord k; push (.bool (Arith.cmp k op a b))
  | .wordShift k op => do
    let n ← popInt; let a ← popWord k
    push (.word k (← liftE (Arith.shift k op a n)))
  | .wordCount k op => do push (.int (Arith.count k op (← popWord k)))
  | .wordDivMod k => do
    let b ← popWord k; let a ← popWord k
    push (.word k (← liftE (Arith.bin k .div a b)))
    push (.word k (← liftE (Arith.bin k .mod a b)))
  | .mulX k => do
    let b ← popWord k; let a ← popWord k
    match Arith.mulX k a b with
    | some v => push v
    | none => fail s!"no widening multiplication for std::{k.name}"
  | .mulH k => do let b ← popWord k; let a ← popWord k; push (.word k (Arith.mulH k a b))
  | .mulHL k => do
    let b ← popWord k; let a ← popWord k
    let (hi, lo) := Arith.mulHL k a b
    push hi; push lo
  | .conv src dst => do
    let n ← match src with
      | none => popInt
      | some k => do pure (Arith.toInt k (← popWord k))
    match dst with
    | none =>
      unless t.intFits n do fail s!"overflow in conversion of {n} to std::int"
      push (.int n)
    | some k => push (Value.ofInt k n)
  | .pushType ty => push (.type ty)
  | .new => do push (.ref (← instantiate (← popType)))
  | .typeName => do push (← newString (← typeName (← popType)).toUTF8)
  | .arrayType emb => do push (.type (← arrayType (← popType) emb))
  | .subtype => do
    let sup ← popType; let sub ← popType
    let m ← get
    set { m with types := ← liftE (m.types.addSuper sub sup) }
  | .closeType => do closeType (← popType)
  | .fieldGet owner off => do
    let p ← parts owner
    push (← readSlot (p.fields[off]?.getD none) s!"field {← eltName owner off false}")
  | .fieldPut owner off => do
    let p ← parts owner
    let v ← pop
    setFields p (p.fields.set! off (some v))
  | .fieldClear owner off init => do
    let p ← parts owner
    setFields p (p.fields.set! off init)
  | .fieldTest owner off => do
    let p ← parts owner
    push (.bool (p.fields[off]?.getD none).isSome)
  | .embedRef owner off => do
    let p ← parts owner
    push (.ref p.embeds[off]!)
  | .fieldsGet owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    push (← readSlot (← chunkAt c)[j]! s!"element {j} of field {← eltName owner arr true}")
  | .fieldsPut owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    chunkSet c j (some (← pop))
  | .fieldsClear owner arr init => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    chunkSet c j init
  | .fieldsTest owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    push (.bool (← chunkAt c)[j]!.isSome)
  | .embedsRef owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    push (← readSlot (← chunkAt c)[j]! "embedded instance")
  | .arrayView owner arr aty => do
    let p ← parts owner
    let (dst, _) ← popArray aty
    heapU fun h => h.viewChunk dst p.arrays[arr]!
  | .arrMake ty => do
    let (a, _) ← popArray ty
    let len ← popInt
    -- Making instances closes their type, as new does.
    if let .array e true := ((← get).types.get ty).kind then closeType e
    let ts := (← get).types
    heapU fun h => h.make ts a len
    push (.ref a)
  | .arrSub ty => do
    let (dst, _) ← popArray ty
    let (_, src) ← popArray ty
    let len ← popInt; let off ← popInt
    let src ← liftE (Heap.view src)
    heapU fun h => h.sub dst src off len
  | .arrSubSelf ty => do
    let (a, v) ← popArray ty
    let len ← popInt; let off ← popInt
    let v ← liftE (Heap.view v)
    heapU fun h => h.sub a v off len
  | .arrIsInit ty => do push (.bool (← popArray ty).2.isSome)
  | .arrLength ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    push (.int v.len)
  | .arrGet ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    let i ← popInt
    push (← readSlot (← liftE ((← getHeap).getElem v i)) "array element")
  | .arrPut ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    let i ← popInt
    let x ← pop
    heapU fun h => h.setElem v i (some x)
  | .arrClear ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    let i ← popInt
    let init := Slot.init (← elemType ty)
    heapU fun h => h.setElem v i init
  | .arrIsEltInit ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    let i ← popInt
    push (.bool (← liftE ((← getHeap).getElem v i)).isSome)
  | .arrRef ty => do
    let v ← liftE (Heap.view (← popArray ty).2)
    let i ← popInt
    push (← readSlot (← liftE ((← getHeap).getElem v i)) "array element")
  | .strConcat => do
    let b ← popBytes; let a ← popBytes
    push (← newString (a ++ b))
  | .fail => do fail (String.fromUTF8? (← popBytes) |>.getD "failure")
  | .toString => do push (← newString (← render (← pop)))
  | .typeOf => do push (.type (← typeOf (← pop)))
  | .isSubtype => do
    let sup ← popType; let sub ← popType
    push (.bool (← isSubtype sub sup))
  | .readByte => do
    let m ← get
    if h : m.inPos < m.input.size then
      set { m with inPos := m.inPos + 1 }
      push (Value.ofInt .u8 m.input[m.inPos].toNat)
    else if m.inEnd then fail "end of input"
    else set { m with waiting := true }
  | .atEof => do
    let m ← get
    if m.inPos < m.input.size then push (.bool false)
    else if m.inEnd then push (.bool true)
    else set { m with waiting := true }
  | .writeByte => do
    match ← pop with
    | .word .u8 x => emit (ByteArray.mk #[x.toNat.toUInt8])
    | _ => fail "write-byte needs a std::u8"
  | .yield => pure ()
  | .callExtern i _ => do
    let n := ((← get).externs[i]?.map (·.name)).getD "?"
    fail s!"{n} is a C function (extern): it only runs in compiled code"
  | .print => do emit (← render (← pop))
  | .println => do emit (← render (← pop)); emit "\n".toUTF8
  | .slotGet c name => do push (← readSlot (← chunkAt c)[0]! s!"local {name}")
  | .slotPut c ty => do
    let v ← pop
    needsWrite v ty "a local variable"
    chunkSet c 0 (some v)
  | .chunkGet c name => do
    let j ← chunkIndex c (← popInt)
    push (← readSlot (← chunkAt c)[j]! s!"element {j} of local array {name}")
  | .chunkPut c ty => do
    let j ← chunkIndex c (← popInt)
    let v ← pop
    needsWrite v ty "a local array"
    chunkSet c j (some v)
  | .chunkView c aty => do
    let (dst, _) ← popArray aty
    heapU fun h => h.viewChunk dst c
  | _ => fail "interpreter primitive outside the interpreter"

end M

end T1k
