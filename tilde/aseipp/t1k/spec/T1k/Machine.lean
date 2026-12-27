-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import Std.Data.HashMap
import T1k.Code
import T1k.Gen.Layout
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

/-- What `M.resolve` knows of a name: the longest parameter list of its
registrations, and the function a call resolved to for each list of types it
looked at. -/
structure Resolved where
  arity : Nat
  fns : Std.HashMap (Array TypeId) FnId := {}
  deriving Inhabited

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
  /-- Standard error not written yet: warnings, and what the program writes
  there (`write-error-byte`). -/
  warnings : ByteArray := .empty
  /-- The status the program ended with (`exit`), which halts it. -/
  exitStatus : Option Nat := none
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
  /-- Resolutions made by `M.resolve`, by name: each is what
  `Dispatch.resolve` gives while `dispatchStamp` holds (`Machine.stamp`). -/
  dispatch : Std.HashMap String Resolved := {}
  dispatchStamp : Nat := 0
  /-- How many times each function was called, when the driver measures
  what the tests cover (`--coverage`); `none` otherwise. -/
  calls : Option (Std.HashMap FnId Nat) := none
  deriving Inhabited

/-- How many registrations, types and sub-typing edges there are, together:
each only grows, so their sum changes whenever one of them does, and with it
what dispatch may resolve a call to. -/
def Machine.stamp (m : Machine) : Nat :=
  m.registry.count + m.types.infos.size + m.types.edges

/-- Machine operations: errors over state. A failed operation's machine is
not used, except to say where it stopped: the token it read last, or the
one the lexer could not read (`Machine.step`). `EStateM` returns a result
and the state in one object, where `ExceptT` over `StateM` takes two. -/
abbrev M := EStateM String Machine

/-- The heap, and the machine without it (`M.heapE`). Out of line, so that
the compiler cannot move the read of the heap after the update of the
machine, where it would be a second reference again. -/
@[noinline] def Machine.takeHeap (m : Machine) : Heap × Machine :=
  (m.heap, { m with heap := {} })

/-- The interpreter state, and the machine without it (`M.onCur`). -/
@[noinline] def Machine.takeInterp (m : Machine) : Interp × Machine :=
  (m.interp, { m with interp := {} })

namespace M

def fail {α : Type} (msg : String) : M α := throw msg

@[inline] def liftE {α : Type} (x : Except String α) : M α :=
  match x with
  | .ok a => pure a
  | .error e => throw e

/-! ## The stack -/

@[inline] def base : M Nat := do
  return (← get).marks.head?.getD 0

/-- Depth of the current (innermost) stack. -/
@[inline] def depth : M Nat := do
  return (← get).stack.size - (← base)

@[inline] def push (v : Value) : M Unit :=
  modify fun m => { m with stack := m.stack.push v }

@[inline] def pop : M Value := do
  if (← depth) == 0 then fail "stack underflow"
  let m ← get
  let v := m.stack.back!
  set { m with stack := m.stack.pop }
  return v

/-- The value at depth `n` (0 is the top). -/
@[inline] def peek (n : Nat) : M Value := do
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

@[inline] def typeOf (v : Value) : M TypeId := do
  liftE ((← get).heap.valueType v)

def isSubtype (a b : TypeId) : M Bool := do
  return (← get).types.isSubtype a b

def typeName (t : TypeId) : M String := do
  return (← get).types.name t

@[inline] def popBool : M Bool := do
  match ← pop with
  | .bool b => return b
  | v => fail s!"expected a std::bool, got a {← typeName (← typeOf v)}"

@[inline] def popInt : M Int := do
  match ← pop with
  | .int n => return n
  | v => fail s!"expected a std::int, got a {← typeName (← typeOf v)}"

@[inline] def popWord (k : IntKind) : M (BitVec k.width) := do
  match ← pop with
  | .word k' x =>
    if h : k' = k then return h ▸ x
    else fail s!"expected a std::{k.name}, got a std::{k'.name}"
  | v => fail s!"expected a std::{k.name}, got a {← typeName (← typeOf v)}"

/-- A reference and whether it is read-only. -/
@[inline] def popRefCap : M (Addr × Bool) := do
  match ← pop with
  | .ref a ro => return (a, ro)
  | v => fail s!"expected an object, got a {← typeName (← typeOf v)}"

@[inline] def popRef : M Addr := do return (← popRefCap).1

/-- Refuses a write through a read-only reference (`docs/design.md`, section
4.2), which the analysis rules out in compiled code. -/
@[inline] def needRw (ro : Bool) : M Unit := do
  if ro then fail "write through a read-only reference"

@[inline] def popType : M TypeId := do
  match ← pop with
  | .type t => return t
  | v => fail s!"expected a std::type, got a {← typeName (← typeOf v)}"

@[inline] def getHeap : M Heap := do return (← get).heap

@[inline] def setHeap (h : Heap) : M Unit := modify fun m => { m with heap := h }

/-- Takes the heap out of the machine while `f` updates it, so that `f`
holds the only reference and updates it in place: reading it with
`getHeap` would leave the machine's reference, and make every update a
copy of the whole heap. A failed `f` leaves the machine without its heap,
which only an error is made from. -/
@[inline] def heapE {α : Type} (f : Heap → Except String (Heap × α)) : M α := do
  match f (← modifyGet Machine.takeHeap) with
  | .ok (h, a) => setHeap h; return a
  | .error e => throw e

@[inline] def heapU (f : Heap → Except String Heap) : M Unit := do
  match f (← modifyGet Machine.takeHeap) with
  | .ok h => setHeap h
  | .error e => throw e

def alloc (o : Obj) : M Addr := heapE fun h => .ok (h.alloc o)

/-- A new string object. -/
def newString (b : ByteArray) : M Value := do
  let st := (← get).strType
  return .ref (← heapE fun h => .ok (h.allocBytes st b)) false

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
  return .ref a false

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
  | .ref a _ =>
    let m ← get
    match ← liftE (m.heap.get a) with
    | .array t view =>
      if t == m.strType && view.isSome then liftE (m.heap.readBytes a)
      else
        let len := view.map (·.len) |>.getD 0
        return s!"<{m.types.name t} {if view.isSome then s!"length {len}" else "uninitialized"}>".toUTF8
    | .struct t .. | .arena t _ => return s!"<{m.types.name t}>".toUTF8
    | .chunk _ | .bytes _ => return "<chunk>".toUTF8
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
  acc "make-in" #[int, t, TypeId.anyArena] (.arrMakeIn t)
  acc "sub" #[int, int, t, t] (.arrSub t)
  acc "copy" #[t, t] (.arrCopy t)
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

/-- The arena type of a capacity, created (with its type function) if new. -/
def arenaType (cap : Int) : M TypeId := do
  let m ← get
  let (ts, t, fresh) ← liftE (m.types.arenaOf cap)
  set { m with types := ts }
  if fresh then registerPrim (ts.name t) #[] (.pushType t)
  return t

/-- Registers the accessors of a structure that just closed, and `copy` on
it (exported from `std`, like the accessors of arrays). -/
def registerStructAccessors (t : TypeId) : M Unit := do
  let info := (← get).types.get t
  let int := TypeId.int
  registerPrim "std::copy" #[t, t] (.copy t)
  exportName "std::copy"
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

@[inline] def topFrame : M Frame := do
  match (← get).frames.back? with
  | some f => return f
  | none => fail "no frame"

@[inline] def setTopFrame (f : Frame) : M Unit :=
  modify fun m => { m with frames := m.frames.pop.push f }

/-- Suspends the step running a primitive that needs input, before it has
changed anything: the opcode that called the primitive (the step advanced
past it, nothing else) runs again once input is supplied. The machine is
the one the step started from, flagged `waiting`. -/
def waitForInput : M Unit := do
  let f ← topFrame
  setTopFrame { f with ip := f.ip - 1 }
  modify fun m => { m with waiting := true }

/-- Enters a function of code: a new frame with fresh locals. -/
def enterCode (c : Code) : M Unit := do
  let mut arrays : Array Addr := #[]
  for la in c.arrays do
    let slots ← if la.embedded then
        (List.range la.len).toArray.mapM fun _ => do return some (.ref (← instantiate la.elem) false)
      else pure #[]
    arrays := arrays.push (← alloc (if la.embedded then .chunk slots else Heap.newChunk la.elem la.len))
  let embeds ← c.embedTypes.mapM instantiate
  let f : Frame := { name := c.name, ops := c.ops, locals := c.localTypes.map Slot.init, arrays,
                     arrayNames := c.arrays.map (·.name), embeds }
  modify fun m => { m with frames := m.frames.push f }

/-- Counts a call of `f`, when calls are counted. -/
@[inline] def countCall (f : FnId) : M Unit :=
  modify fun m => match m.calls with
    | none => m
    | some c => { m with calls := some (c.insert f (c.getD f 0 + 1)) }

/-- Arranges for a function to run next: its frame for code, a frame that
runs it for a primitive. -/
def invoke (f : FnId) : M Unit := do
  match (← get).fns[f]? with
  | some (.code c) => countCall f; enterCode c
  | some (.prim n _) =>
    let fr : Frame := { name := n, ops := #[.callFn f, .ret] }
    modify fun m => { m with frames := m.frames.push fr }
  | none => fail s!"invalid function {f}"

/-- Resolves a call through dispatch. -/
def resolve (name : String) : M FnId := do
  let m ← get
  -- A resolution made before stands while nothing it depends on changed.
  let stamp := m.stamp
  let known := if stamp == m.dispatchStamp then m.dispatch[name]? else none
  let arity := match known with
    | some r => r.arity
    | none => Dispatch.maxArity (m.registry.get name)
  let n := Nat.min arity (← depth)
  let mut tys : Array TypeId := #[]
  for i in [0:n] do
    tys := tys.push (← typeOf (← peek (n - 1 - i)))
  if let some r := known then
    if let some f := r.fns[tys]? then return f
  let f ← liftE (Dispatch.resolve m.types name (m.registry.get name) tys)
  modify fun m =>
    let cache := if stamp == m.dispatchStamp then m.dispatch else {}
    let r := cache[name]?.getD { arity }
    { m with dispatch := cache.insert name { r with fns := r.fns.insert tys f },
             dispatchStamp := stamp }
  return f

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
  let (a, ro) ← popRefCap
  let m ← get
  return { ← liftE (m.heap.structOf m.types a owner) with ro }

/-- The instance holding the elements of `owner` in the reference on top of
the stack, for writing one: its address alone, so that no reference to its
fields outlives the write. -/
def popWritable (owner : TypeId) : M Addr := do
  let (a, ro) ← popRefCap
  needRw ro
  let m ← get
  liftE (m.heap.findExtended m.types a owner)

/-- Element `j` of the chunk at `c`. -/
@[inline] def slotAt (c : Addr) (j : Nat) : M Slot := do liftE ((← getHeap).slotAt c j)

def chunkIndex (c : Addr) (i : Int) : M Nat := do
  let n ← liftE ((← getHeap).chunkSize c)
  if 0 ≤ i && i < n then return i.toNat
  else fail s!"index {i} out of bounds (length {n})"

def chunkSet (c : Addr) (j : Nat) (x : Slot) : M Unit :=
  heapU fun h => h.setSlot c j x

/-- An array instance as an accessor sees it: its address, its view, and
whether it was reached through a read-only reference. -/
structure ArrRef where
  addr : Addr
  view : Option View
  ro : Bool

/-- Whether the elements may be written: through a read-write reference, and
a view that is not read-only. -/
def ArrRef.eltRo (a : ArrRef) : Bool := a.ro || (a.view.map (·.ro)).getD false

/-- The array instance holding the elements of array type `t` in the object
on top of the stack. -/
def popArray (t : TypeId) : M ArrRef := do
  let (a, ro) ← popRefCap
  let m ← get
  let (addr, view) ← liftE (m.heap.arrayOf m.types a t)
  return { addr, view, ro }

def elemType (t : TypeId) : M TypeId := do
  match ((← get).types.get t).kind with
  | .array e _ => return e
  | _ => fail "not an array type"

@[inline] def readSlot (s : Slot) (what : String) : M Value :=
  match s with
  | some v => pure v
  | none => fail s!"reading uninitialized {what}"

def arenaLocal : String :=
  "an arena is only a local instance (local NAME && (N arena) end)"

/-- Takes the block for `bytes` of contents from the arena at `a`, as
compiled code would (`Gen.arenaBlock`), or aborts if it has no room. -/
def charge (a : Addr) (bytes : Nat) : M Unit := do
  match ← liftE ((← getHeap).get a) with
  | .arena t used =>
    let cap := match ((← get).types.get t).kind with | .arena c => c | _ => 0
    let need := Gen.arenaBlock bytes
    if need > cap - used then fail s!"arena of {cap} bytes exhausted"
    heapU fun h => .ok (h.set a (.arena t (used + need)))
  | _ => fail "new-in and make-in need an arena"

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
  | .eq => do let b ← pop; let a ← pop; push (.bool (a.same b))
  | .ne => do let b ← pop; let a ← pop; push (.bool !(a.same b))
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
  | .new => do
    let ty ← popType
    if (← get).types.isArena ty then fail arenaLocal
    push (.ref (← instantiate ty) false)
  | .arenaType => do push (.type (← arenaType (← popInt)))
  | .newIn => do
    let (a, aro) ← popRefCap
    let ty ← popType
    needRw aro
    if (← get).types.isArena ty then fail arenaLocal
    closeType ty
    let m ← get
    charge a (← liftE (Gen.instanceBytes m.target m.types ty)).1
    push (.ref (← instantiate ty) false)
  | .arrayType emb => do push (.type (← arrayType (← popType) emb))
  | .subtype => do
    let sup ← popType; let sub ← popType
    let m ← get
    set { m with types := ← liftE (m.types.addSuper sub sup) }
  | .closeType => do closeType (← popType)
  | .fieldGet owner off => do
    let p ← parts owner
    match p.fields[off]?.getD none with
    | some v => push (v.through p.ro)
    | none => fail s!"reading uninitialized field {← eltName owner off false}"
  | .fieldPut owner off => do
    let a ← popWritable owner
    let v ← pop
    heapU fun h => h.setField a off (some v)
  | .fieldClear owner off init => do
    let a ← popWritable owner
    heapU fun h => h.setField a off init
  | .fieldTest owner off => do
    let p ← parts owner
    push (.bool (p.fields[off]?.getD none).isSome)
  | .embedRef owner off => do
    let p ← parts owner
    push (.ref p.embeds[off]! p.ro)
  | .fieldsGet owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    match ← slotAt c j with
    | some v => push (v.through p.ro)
    | none => fail s!"reading uninitialized element {j} of field {← eltName owner arr true}"
  | .fieldsPut owner arr => do
    let p ← parts owner
    needRw p.ro
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    chunkSet c j (some (← pop))
  | .fieldsClear owner arr init => do
    let p ← parts owner
    needRw p.ro
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    chunkSet c j init
  | .fieldsTest owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    push (.bool (← slotAt c j).isSome)
  | .embedsRef owner arr => do
    let p ← parts owner
    let c := p.arrays[arr]!
    let j ← chunkIndex c (← popInt)
    push ((← readSlot (← slotAt c j) "embedded instance").through p.ro)
  | .arrayView owner arr aty => do
    let p ← parts owner
    let dst ← popArray aty
    needRw dst.ro
    heapU fun h => h.viewChunk dst.addr p.arrays[arr]! p.ro
  | .arrMake ty => do
    let a ← popArray ty
    needRw a.ro
    let len ← popInt
    -- Making instances closes their type, as new does.
    if let .array e true := ((← get).types.get ty).kind then closeType e
    let ts := (← get).types
    heapU fun h => h.make ts a.addr len
    push (.ref a.addr false)
  | .arrMakeIn ty => do
    let (ar, aro) ← popRefCap
    let a ← popArray ty
    needRw a.ro
    needRw aro
    let len ← popInt
    if len < 0 then fail s!"cannot make an array of negative length {len}"
    if let .array e true := ((← get).types.get ty).kind then closeType e
    let m ← get
    charge ar (len.toNat * (← liftE (Gen.elementBytes m.target m.types ty)))
    let ts := (← get).types
    heapU fun h => h.make ts a.addr len
    push (.ref a.addr false)
  | .arrSub ty => do
    let dst ← popArray ty
    needRw dst.ro
    let src ← popArray ty
    let len ← popInt; let off ← popInt
    let v ← liftE (Heap.view src.view)
    heapU fun h => h.sub dst.addr v off len src.ro
  | .arrCopy ty => do
    let d ← popArray ty
    let s ← popArray ty
    let sv ← liftE (Heap.view s.view)
    let dv ← liftE (Heap.view d.view)
    needRw d.eltRo
    let ts := (← get).types
    heapU fun h => h.copyElems ts ty sv dv s.eltRo
  | .arrIsInit ty => do push (.bool (← popArray ty).view.isSome)
  | .arrLength ty => do
    let v ← liftE (Heap.view (← popArray ty).view)
    push (.int v.len)
  | .arrGet ty => do
    let a ← popArray ty
    let v ← liftE (Heap.view a.view)
    let i ← popInt
    push ((← readSlot (← liftE ((← getHeap).getElem v i)) "array element").through a.eltRo)
  | .arrPut ty => do
    let a ← popArray ty
    let v ← liftE (Heap.view a.view)
    let i ← popInt
    let x ← pop
    needRw a.eltRo
    heapU fun h => h.setElem v i (some x)
  | .arrClear ty => do
    let a ← popArray ty
    let v ← liftE (Heap.view a.view)
    let i ← popInt
    needRw a.eltRo
    let init := Slot.init (← elemType ty)
    heapU fun h => h.setElem v i init
  | .arrIsEltInit ty => do
    let v ← liftE (Heap.view (← popArray ty).view)
    let i ← popInt
    push (.bool (← liftE ((← getHeap).getElem v i)).isSome)
  | .arrRef ty => do
    let a ← popArray ty
    let v ← liftE (Heap.view a.view)
    let i ← popInt
    push ((← readSlot (← liftE ((← getHeap).getElem v i)) "array element").through a.eltRo)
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
      let b := m.input[m.inPos]
      set { m with inPos := m.inPos + 1 }
      push (Value.ofInt .u8 b.toNat)
    else if m.inEnd then fail "end of input"
    else waitForInput
  | .atEof => do
    let m ← get
    if m.inPos < m.input.size then push (.bool false)
    else if m.inEnd then push (.bool true)
    else waitForInput
  | .writeByte => do
    match ← pop with
    | .word .u8 x => emit (ByteArray.mk #[x.toNat.toUInt8])
    | _ => fail "write-byte needs a std::u8"
  | .yield => pure ()
  | .writeErrorByte => do
    match ← pop with
    | .word .u8 x => modify fun m => { m with warnings := m.warnings.push x.toNat.toUInt8 }
    | _ => fail "write-error-byte needs a std::u8"
  | .exit => do
    let n ← popInt
    unless 0 ≤ n && n ≤ 255 do fail s!"exit status {n} out of range (0 to 255)"
    modify fun m => { m with exitStatus := some n.toNat, frames := #[] }
  | .callExtern i _ => do
    let n := ((← get).externs[i]?.map (·.name)).getD "?"
    fail s!"{n} is a C function (extern): it only runs in compiled code"
  | .print => do emit (← render (← pop))
  | .println => do emit (← render (← pop)); emit "\n".toUTF8
  | .slotGet c name => do push (← readSlot (← slotAt c 0) s!"local {name}")
  | .slotPut c ty => do
    let v ← pop
    needsWrite v ty "a local variable"
    chunkSet c 0 (some v)
  | .chunkGet c name => do
    let j ← chunkIndex c (← popInt)
    push (← readSlot (← slotAt c j) s!"element {j} of local array {name}")
  | .chunkPut c ty => do
    let j ← chunkIndex c (← popInt)
    let v ← pop
    needsWrite v ty "a local array"
    chunkSet c j (some v)
  | .chunkView c aty => do
    let dst ← popArray aty
    needRw dst.ro
    heapU fun h => h.viewChunk dst.addr c
  -- The analysis proves that freeze leaves no read-write reference; the
  -- interpreter, which does not enforce region rules, makes the same
  -- read-only reference as readonly.
  | .readonly | .freeze => do push (← pop).readonly
  | .copy ty => do
    let (d, dro) ← popRefCap
    let (s, sro) ← popRefCap
    needRw dro
    let m ← get
    let d ← liftE (m.heap.findExtended m.types d ty)
    let s ← liftE (m.heap.findExtended m.types s ty)
    let ts := m.types
    heapU fun h => h.copy ts ty s d sro
  | _ => fail "interpreter primitive outside the interpreter"

end M

end T1k
