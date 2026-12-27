-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Std.Data.HashMap
import T1k.Analysis.Flow
import T1k.Gen.Asm
import T1k.Gen.Image
import T1k.Gen.Layout
import T1k.Gen.Reg
import T1k.Gen.Opt

/-!
# Instruction selection

Turns the analysed call graph into compiled functions for the register VM
(`docs/design.md`, section 6.2): stack code, which `lower` (`Reg.lean`)
turns into register code. The analysis gives, for every opcode of
every node, the abstract stack and locals it runs with, hence the storage
class of each slot; selection picks the instructions for that shape:

* a stack word becomes one permutation per stack (`OPERM`, `WPERM`), or
  nothing, when it only exchanges references with integers, which
  lowering turns into nothing at all;
* a call with one target becomes `CALL` of the compiled function of the
  child node, or the instructions of the primitive it resolves to;
* each local gets a slot of its class; local instances and arrays, a place
  in the frame of bytes.

Nodes are compiled in the analysis's order, reversed: the nodes a node
calls first. A node whose compiled code and frame are identical
to an earlier one's reuses that function: this is all the merging there
is, so merging never adds run-time dispatch.

The bounds come from the register code: where each function's windows
start at most, along the call chains (its caller's start plus its call's
first argument), and their sizes bound the slots; the longest chain and
the frame sizes along it bound the return stack and the frames.
-/

namespace T1k.Gen

open Analysis

/-- What a `CONST` pushes: a static object, or a type descriptor. -/
inductive Const
  | obj (a : Addr)
  | desc (t : TypeId)
  deriving DecidableEq, Hashable, Repr, Inhabited

/-- Instances whose headers a function's prologue writes: `count` of type
`ty` at offset `off` of the frame, `stride` bytes apart. -/
structure Init where
  off : Nat
  ty : TypeId
  count : Nat
  stride : Nat
  deriving DecidableEq, Hashable, Repr, Inhabited

/-- References at offset `off` of a frame or an instance: `count` of them,
`stride` bytes apart. The collector's map. -/
structure Span where
  off : Nat
  count : Nat
  stride : Nat
  deriving DecidableEq, Hashable, Repr, Inhabited

/-- A compiled function: its register code (`Reg.lean`), the sizes of its
windows of object and word slots, its parameters and results of each
kind, and its frame of bytes for local instances and arrays, with the
headers its prologue writes and its references. -/
structure CFn where
  name : String
  code : Array RInstr
  nr : Nat
  nw : Nat
  npr : Nat
  npw : Nat
  nrr : Nat
  nrw : Nat
  frameSize : Nat
  inits : Array Init
  spans : Array Span
  deriving DecidableEq, Hashable, Repr, Inhabited

/-- The slots of a local variable: one of the object window if it ever
holds references, one of the word window if it ever holds a value of a
restricted type, whichever: a word slot holds any of them as a canonical
64-bit word, so a local may hold a u16 at one point and a bool at another
in the one slot. The analysis never lets a local hold references and words
at one point (it forbids merging a restricted type with anything else), so
every read and write knows which of its slots it means, by the class of
the value. -/
structure LocalSlots where
  r : Option Nat := none
  w : Option Nat := none
  deriving Inhabited

/-- Where a node keeps its locals: the slots of each local variable (none
if it is never written), its locals of each window, and the offsets of its
local instances and arrays in its frame of bytes. -/
structure Frame where
  locals : Array LocalSlots
  nlr : Nat
  nlw : Nat
  embeds : Array Nat
  arrays : Array Nat
  size : Nat
  inits : Array Init
  /-- Local arrays of references. -/
  spans : Array Span
  deriving Inhabited

structure GenState where
  m : Machine
  L : Layouts
  consts : Array Const := #[]
  /-- The descriptor table; `std::type` comes first, as descriptors are
  objects of that type. -/
  types : Array TypeId := #[TypeId.type]
  fns : Array CFn := #[]
  fnIndex : Std.HashMap CFn Nat := {}
  /-- The next fresh label of the function being compiled. -/
  label : Nat := 0
  deriving Inhabited

abbrev GenM := StateT GenState (Except String)

namespace GenM

def liftE {α : Type} : Except String α → GenM α
  | .ok a => pure a
  | .error e => throw e

def target : GenM Target := do return (← get).m.target

def typeIndex (t : TypeId) : GenM Nat := do
  let s ← get
  match s.types.findIdx? (· == t) with
  | some i => return i
  | none => set { s with types := s.types.push t }; return s.types.size

/-- Whether two static objects are arrays of the same type and contents
(of bytes or references): their identity cannot be seen, as `=` compares
arrays element by element, so a constant serves for both. -/
def sameArray (m : Machine) (a b : Addr) : Bool :=
  match m.heap.get a, m.heap.get b with
  | .ok (.array t (some v)), .ok (.array t' (some v')) =>
    t == t' && (match (m.types.get t).kind with | .array _ emb => !emb | _ => false) &&
      (m.heap.viewSlots v).toOption == (m.heap.viewSlots v').toOption
  | _, _ => false

/-- The index of a constant; a type it denotes gets a descriptor. -/
def constIndex (c : Const) : GenM Nat := do
  if let .desc t := c then discard <| typeIndex t
  let s ← get
  let same (d : Const) : Bool := match c, d with
    | .obj a, .obj b => a == b || sameArray s.m a b
    | _, _ => c == d
  match s.consts.findIdx? same with
  | some i => return i
  | none => set { s with consts := s.consts.push c }; return s.consts.size

def freshLabel : GenM Nat :=
  modifyGet fun s => (s.label, { s with label := s.label + 1 })

end GenM

open GenM

/-- The storage class of a slot. -/
def classOf (s : ASet) : Sto :=
  match s.restrictedType? with
  | some t => Sto.ofType t
  | none => .ref

/-- The alignment of frames, which is that of anything they hold. -/
def frameAlign (tg : Target) : Nat :=
  [tg.ptrAlign, tg.align32, tg.align64].foldl Nat.max 1

/-- The instruction that pushes the integer `v` of class `s`: its 64 bits
in a word slot, wrapped to the class and extended. -/
def lit (tg : Target) (s : Sto) (v : Int) : Instr :=
  .op .lit [zigzag (signedBits 64 (canonical tg s v))]

/-- The number a restricted value stands for. -/
def valueNum : Value → Option Int
  | .bool b => some (if b then 1 else 0)
  | .int n => some n
  | .word k x => some (Value.wordInt k x)
  | _ => none

/-- A stack word: it takes the slots `inputs` (deepest first) and leaves
the inputs numbered `out` (deepest first). On each physical stack, that is
a permutation of the cells, unless it leaves them as they are. -/
def perm (tg : Target) (inputs : Array Sto) (out : List Nat) : Except String (Array Instr) := do
  let (pos, no, nw) := inputs.foldl (init := (#[], 0, 0)) fun (pos, no, nw) s =>
    let (co, cw) := s.cells tg
    (pos.push (List.range' no co, List.range' nw cw), no + co, nw + cw)
  let os := out.flatMap fun j => pos[j]!.1
  let ws := out.flatMap fun j => pos[j]!.2
  let limit := 32
  if no > limit || nw > limit then
    throw s!"a stack word reaches deeper than the VM's {limit} cells"
  let mut code := #[]
  if os != List.range no then code := code.push (.op .operm ([no, os.length] ++ os))
  if ws != List.range nw then code := code.push (.op .wperm ([nw, ws.length] ++ ws))
  return code

/-- The constant depth of `pick` or `roll`, on top of the stack. -/
def depthConst (st : AStack) : Except String Nat :=
  match st.head?.map (·.vals.toList) with
  | some [v] => match v.lit with
    | some k => if k ≥ 0 then .ok k.toNat else .error "negative depth"
    | none => .error "pick and roll need a constant depth"
  | _ => .error "pick and roll need a constant depth"

def primName (p : Prim) : String := (repr p).pretty

/-- The position on the object stack of the slot at `depth` on the abstract
stack: the references above it. -/
def osDepth (st : AStack) (depth : Nat) : Nat :=
  ((st.take depth).filter fun s => classOf s == .ref).length

/-- Dispatch on the run-time type of the reference at `depth`: the cases,
grouped by the code they run, each followed by a jump to the end. The
analysis knows the exact types a slot may hold, so a type case compares
descriptors and needs no sub-typing at run time. -/
def typeCase {α : Type} [BEq α] (st : AStack) (depth : Nat) (cases : List (TypeId × α))
    (body : α → GenM (Array Instr)) : GenM (Array Instr) := do
  let keys := (cases.map (·.2)).eraseDups
  match keys with
  | [k] => body k
  | _ =>
    let join ← freshLabel
    let labels ← keys.mapM fun _ => freshLabel
    let entries ← cases.mapM fun (t, k) => do
      return (← typeIndex t, labels[keys.idxOf k]!)
    let mut code := #[Instr.tcase (osDepth st depth) entries]
    for (k, l) in keys.zip labels do
      code := (code.push (.label l)) ++ (← body k) |>.push (.jump .jmp join)
    return code.push (.label join)

/-- The code of an accessor of `owner`'s elements on the object on top of
the stack, given the offset of `owner`'s part, which may depend on the
object's type (through extension). -/
def byPart (st : AStack) (owner : TypeId) (body : Nat → GenM (Array Instr)) :
    GenM (Array Instr) := do
  let L := (← get).L
  let s := st[0]?.getD ASet.empty
  let cases ← s.types.toList.mapM fun t => do return (t, ← liftE (L.extOffset t owner))
  if cases.isEmpty then body 0 else typeCase st 0 cases body

def fieldType (ts : Types) (owner : TypeId) (i : Nat) : GenM TypeId :=
  match (ts.get owner).elts.findSome? fun e =>
      match e.kind with | .field ft => if e.off == i then some ft else none | _ => none with
  | some t => pure t
  | none => throw s!"type {ts.name owner} has no field {i}"

/-- An embedded array of a structure: its length, element type, and whether
it holds instances. -/
def arrayElt (ts : Types) (owner : TypeId) (i : Nat) : GenM (Nat × TypeId × Bool) :=
  match (ts.get owner).elts.findSome? fun e =>
      match e.kind with
      | .fields n t => if e.off == i then some (n, t, false) else none
      | .embeds n t => if e.off == i then some (n, t, true) else none
      | _ => none with
  | some r => pure r
  | none => throw s!"type {ts.name owner} has no array {i}"

/-- Refuses to store a value in a slot of another storage class (an integer
in a field declared `std::object`, say), which compiled code cannot do. -/
def checkStore (slot value : Sto) : GenM Unit := do
  if slot != value then
    throw s!"a value of storage class {value.code} cannot be stored in a slot of class \
      {slot.code} in compiled code"

/-- The size of the elements of an array of `elem`, values or instances. -/
def eltSize (elem : TypeId) (embedded : Bool) : GenM Nat := do
  if embedded then return (← liftE ((← get).L.instanceSize elem)).1
  else return (Sto.ofType elem).size (← target)

/-- The instructions of a primitive applied to stack `st` (top first). -/
def selPrim (p : Prim) (st : AStack) : GenM (Array Instr) := do
  let tg ← target
  let cls (i : Nat) : Sto := classOf (st[i]?.getD {})
  let inputs (k : Nat) : Array Sto := ((st.take k).reverse.map classOf).toArray
  let word (k : Nat) (out : List Nat) : GenM (Array Instr) := liftE (perm tg (inputs k) out)
  let kc (k : IntKind) : Nat := (Sto.word k).code
  let unsupported : GenM (Array Instr) :=
    throw s!"{primName p} is not supported by the VM yet"
  match p with
  | .dup => word 1 [0, 0]
  | .drop => word 1 []
  | .swap => word 2 [1, 0]
  | .over => word 2 [0, 1, 0]
  | .rot => word 3 [1, 2, 0]
  | .nrot => word 3 [2, 0, 1]
  | .pick => do
    let d ← liftE (depthConst st)
    word (d + 2) (List.range (d + 1) ++ [0])
  | .roll => do
    let d ← liftE (depthConst st)
    word (d + 2) ((List.range (d + 1)).drop 1 ++ [0])
  | .eq | .ne => do
    let (a, b) := (cls 1, cls 0)
    -- Values of different classes are of different types: never equal.
    let body ← if a == b then pure #[Instr.op .eq [a.code]]
      else do return (← word 2 []).push (lit tg .bool 0)
    match p with
    | .ne => return body.push (.op .bool [0])
    | _ => return body
  | .bnot => return #[.op .bool [0]]
  | .band => return #[.op .bool [1]]
  | .bor => return #[.op .bool [2]]
  | .bxor => return #[.op .bool [3]]
  | .beqv => return #[.op .bool [4]]
  | .intBin op => return #[.op .ibin [op.code]]
  | .intUn op => return #[.op .iun [op.code]]
  | .intCmp op => return #[.op .icmp [op.code]]
  | .intShift op => return #[.op .ishift [op.code]]
  | .intDivMod => return #[.op .idivmod []]
  | .wordBin k op => return #[.op .wbin [kc k, op.code]]
  | .wordUn k op => return #[.op .wun [kc k, op.code]]
  | .wordCmp k op => return #[.op .wcmp [kc k, op.code]]
  | .wordShift k op => return #[.op .wshift [kc k, op.code]]
  | .wordCount k op => return #[.op .wcount [kc k, op.code]]
  | .wordDivMod k => return #[.op .wdivmod [kc k]]
  | .mulX k => return #[.op .mulx [kc k]]
  | .mulHL k => return #[.op .mulhl [kc k]]
  | .conv src dst =>
    let code (k? : Option IntKind) : Nat := match k? with
      | some k => kc k
      | none => Sto.int.code
    return if src == dst then #[] else #[.op .conv [code src, code dst]]
  | .pushType t => return #[.op .const [← constIndex (.desc t)]]
  | .print | .println =>
    return #[.op (if p matches .print then .print else .println) [(cls 0).code]]
  | .fail => return #[.op .fail []]
  | .typeOf =>
    -- A slot of one type (every restricted one) has a known type.
    match (st[0]?.getD ASet.empty).types.toList with
    | [t] => return (← word 1 []).push (.op .const [← constIndex (.desc t)])
    | ts => do
      for t in ts do discard <| typeIndex t
      return #[.op .typeof []]
  | .isSubtype => return #[.op .subtype []]
  | .new => return #[.op .new []]
  | .arrMake _ => return #[.op .amake []]
  | .newIn => return #[.op .newin []]
  | .arrMakeIn _ => return #[.op .makein []]
  | .strConcat => return #[.op .scat []]
  | .toString => return #[.op .tostr [(cls 0).code]]
  | .readByte => return #[.op .readb []]
  | .atEof => return #[.op .eof []]
  | .writeByte => return #[.op .writeb []]
  | .writeErrorByte => return #[.op .writeeb []]
  | .exit => return #[.op .exit []]
  | .yield => return #[.op .yield []]
  | .callExtern i _ => return #[.op .extern [i]]
  -- Capabilities are the analysis's: compiled code does not represent them.
  | .readonly | .freeze => return #[]
  | .copy t => do
    -- Each instance's part of type `t`, then the bytes after its header.
    let (size, _) ← liftE ((← get).L.instanceSize t)
    let part (s : AStack) : GenM (Array Instr) :=
      byPart s t fun off => return if off == 0 then #[] else #[.op .eref [off]]
    let dst ← part st
    let src ← part (match st with | d :: s :: r => s :: d :: r | _ => st)
    return dst ++ (← word 2 [1, 0]) ++ src |>.push (.op .copy [size])
  | .fieldGet owner i | .fieldPut owner i | .fieldClear owner i _ | .fieldTest owner i => do
    let L := (← get).L
    let s := Sto.ofType (← fieldType L.types owner i)
    let fo ← liftE (L.fieldOffset owner i)
    let body (part : Nat) : GenM (Array Instr) := do
      let off := part + fo
      match p with
      | .fieldGet .. =>
        let get := Instr.op .fget [s.code, off]
        -- A reference may be missing: the VM names the field.
        if s == .ref then return #[.note s!"field {L.types.eltName owner i false}", get]
        else return #[get]
      | .fieldPut .. => checkStore s (cls 1); return #[.op .fput [s.code, off]]
      | .fieldClear .. => return #[.op .fclr [s.code, off]]
      | _ =>
        -- Restricted fields are always initialized.
        if s == .ref then return #[.op .ftest [off]]
        else return (← word 1 []).push (lit tg .bool 1)
    byPart st owner body
  | .embedRef owner i => do
    let eo ← liftE ((← get).L.embedOffset owner i)
    byPart st owner fun part => return #[.op .eref [part + eo]]
  | .fieldsGet owner i | .fieldsPut owner i | .fieldsClear owner i _ | .fieldsTest owner i
  | .embedsRef owner i | .arrayView owner i _ => do
    let L := (← get).L
    let (n, et, emb) ← arrayElt L.types owner i
    let s := Sto.ofType et
    let ao ← liftE (L.arrayOffset owner i)
    let body (part : Nat) : GenM (Array Instr) := do
      let off := part + ao
      match p with
      | .fieldsGet .. =>
        let get := Instr.op .xget [s.code, off, n]
        if s == .ref then return #[.note s!"field {L.types.eltName owner i true}", get]
        else return #[get]
      | .fieldsPut .. => checkStore s (cls 2); return #[.op .xput [s.code, off, n]]
      | .fieldsClear .. => return #[.op .xclr [s.code, off, n]]
      | .fieldsTest .. => return #[.op .xtest [s.code, off, n]]
      | .embedsRef .. => return #[.op .xref [← eltSize et true, off, n]]
      | _ => return #[.op .xview [← eltSize et emb, off, n]]
    byPart st owner body
  | .arrGet t | .arrPut t | .arrClear t | .arrIsEltInit t | .arrRef t | .arrLength t
  | .arrIsInit t | .arrSub t | .arrCopy t => do
    let (e, emb) ← match ((← get).L.types.get t).kind with
      | .array e emb => pure (e, emb)
      | _ => throw "array accessor on a non-array type"
    let s := Sto.ofType e
    match p with
    | .arrGet _ => return #[.op .aget [s.code]]
    | .arrPut _ => checkStore s (cls 2); return #[.op .aput [s.code]]
    | .arrClear _ => return #[.op .aclr [s.code]]
    | .arrIsEltInit _ => return #[.op .atest [s.code]]
    | .arrRef _ => return #[.op .aref [← eltSize e true]]
    | .arrLength _ => return #[.op .alen []]
    | .arrIsInit _ => return #[.op .ainit []]
    | .arrSub _ => return #[.op .asub [← eltSize e emb]]
    | _ => return #[.op .acopy [← eltSize e emb]]
  | _ => unsupported

/-- What instruction selection needs to know about the node it compiles. -/
structure NodeCtx where
  x : Node
  frame : Frame
  /-- The compiled function of each node compiled so far. -/
  nodeFn : Array (Option Nat)

/-- The slot of local `i` that holds a value of class `cls`. -/
def localSlot (ctx : NodeCtx) (i : Nat) (cls : Sto) : GenM Nat := do
  let ls := ctx.frame.locals[i]?.getD {}
  match (if cls == .ref then ls.r else ls.w) with
  | some n => pure n
  | none => throw s!"local {i} has no slot for {if cls == .ref then "references" else "words"}"

/-- Every combination of the types of the top slots that a call by name
may see, top first, with the function it resolves to. -/
def dispatchCombos (m : Machine) (name : String) (st : AStack) :
    Except String (List (List TypeId × FnId)) := do
  let regs := m.registry.get name
  let k := Nat.min (Dispatch.maxArity regs) st.length
  let top := (st.take k).toArray.reverse
  let combos : List (List TypeId) :=
    top.toList.foldr (fun s acc => s.types.toList.flatMap fun t => acc.map (t :: ·)) [[]]
  combos.mapM fun c => do return (c.reverse, ← Dispatch.resolve m.types name regs c.toArray)

/-- The instructions of a call of `f`, given the stack it receives. -/
def callOne (ctx : NodeCtx) (pc : Nat) (f : FnId) (stack : AStack) : GenM (Array Instr) := do
  match (← get).m.fns[f]? with
  | some (.code _) =>
    match ctx.x.children.find? (·.1 == (pc, f)) with
    | some (_, k) =>
      match ctx.nodeFn[k]?.getD none with
      | some i => return #[.op .call [i]]
      | none => throw "callee not compiled"
    | none => throw "call without a node"
  | some (.prim _ p) => selPrim p stack
  | none => throw s!"invalid function {f}"

/-- A decision tree over the types of the top slots, one slot at a time
from the top, down to combinations that all resolve to one function. `fuel`
exceeds the number of slots. -/
def dispatchTree (ctx : NodeCtx) (pc : Nat) (st : AStack) :
    Nat → Nat → List (List TypeId × FnId) → GenM (Array Instr)
  | 0, _, _ => throw "dispatch deeper than its arguments"
  | fuel + 1, d, combos => do
    match (combos.map (·.2)).eraseDups with
    | [f] =>
      -- The stack this target sees: each slot narrowed to its types here.
      let narrowed := (List.range st.length).map fun i =>
        let s := st[i]!
        if combos.all (·.1.length > i) then
          let ts := combos.map (·.1[i]!)
          ({ vals := s.vals.filter (ts.contains ·.ty) } : ASet)
        else s
      callOne ctx pc f narrowed
    | _ =>
      let cases := combos.map fun (c, _) => (c[d]!, c[d]!)
      typeCase st d cases fun t => dispatchTree ctx pc st fuel (d + 1) (combos.filter (·.1[d]! == t))

/-- The instructions of a call, which the analysis resolved for every
combination of the types on the stack: a call of the one target, or a
decision tree over the run-time types of the arguments. -/
def selCall (ctx : NodeCtx) (pc : Nat) (op : Op) (st : AStack) : GenM (Array Instr) := do
  let m := (← get).m
  match op with
  | .callFn f => callOne ctx pc f st
  | .call name _ =>
    match (← liftE (resolveCallIn m name st)).toList with
    | [(f, stack)] => callOne ctx pc f stack
    | _ =>
      let combos ← liftE (dispatchCombos m name st)
      dispatchTree ctx pc st (st.length + 1) 0 combos
  | _ => throw "not a call"

def selOp (ctx : NodeCtx) (pc : Nat) (st : State) (op : Op) : GenM (Array Instr) := do
  let tg ← target
  match op with
  | .const v =>
    match v with
    | .type t => return #[.op .const [← constIndex (.desc t)]]
    | .ref a _ => return #[.op .const [← constIndex (.obj a)]]
    | v => match valueNum v, v.basicType? with
      | some n, some t => return #[lit tg (Sto.ofType t) n]
      | _, _ => throw "unexpected constant"
  | .getLocal i =>
    let s := classOf (st.locals[i]?.getD {})
    return #[.op .lget [s.code, ← localSlot ctx i s]]
  | .putLocal i _ =>
    let s := classOf (st.stack[0]?.getD {})
    return #[.op .lput [s.code, ← localSlot ctx i s]]
  | .refLocal i => return #[.op .lref [ctx.frame.embeds[i]!]]
  | .getLocalIdx a | .putLocalIdx a _ | .refLocalIdx a | .viewLocal a _ => do
    let la := ctx.x.code.arrays[a]!
    let s := Sto.ofType la.elem
    let base := Instr.op .lref [ctx.frame.arrays[a]!]
    let size ← eltSize la.elem la.embedded
    match op with
    | .getLocalIdx _ =>
      let get := Instr.op .xget [s.code, 0, la.len]
      if s == .ref then return #[base, .note s!"local array {la.name}", get]
      else return #[base, get]
    | .putLocalIdx .. =>
      checkStore s (classOf (st.stack[1]?.getD {}))
      return #[base, .op .xput [s.code, 0, la.len]]
    | .refLocalIdx _ => return #[base, .op .xref [size, 0, la.len]]
    | _ => return #[base, .op .xview [size, 0, la.len]]
  | .jump t => return #[.jump .jmp t]
  | .jumpIf t => return #[.jump .jnz t]
  | .jumpIfNot t => return #[.jump .jz t]
  | .ret => return #[.op .ret []]
  | .prim p => selPrim p st.stack
  | .call .. | .callFn _ => selCall ctx pc op st.stack

/-- The frame of a node. A local has a slot in each window whose class
some value it holds, at some point of the node, has (`LocalSlots`). -/
def frameOf (x : Node) : GenM Frame := do
  let tg ← target
  let c := x.code
  let n := c.localTypes.size
  let mut refs : Array Bool := Array.replicate n false
  let mut words : Array Bool := Array.replicate n false
  for st? in x.states do
    if let some st := st? then
      for i in [0:Nat.min st.locals.size n] do
        let s := st.locals[i]!
        unless s.isEmpty do
          if classOf s == .ref then refs := refs.set! i true else words := words.set! i true
  let L := (← get).L
  -- Locals: the slots of each window, in order.
  let mut nlr := 0
  let mut nlw := 0
  let mut locals : Array LocalSlots := #[]
  for i in [0:n] do
    let mut ls : LocalSlots := {}
    if refs[i]! then
      ls := { ls with r := some nlr }
      nlr := nlr + 1
    if words[i]! then
      ls := { ls with w := some nlw }
      nlw := nlw + 1
    locals := locals.push ls
  let mut items : Array (Nat × Nat) := #[]
  for t in c.embedTypes do
    items := items.push (← liftE (L.instanceSize t))
  let mut strides : Array Nat := #[]
  for la in c.arrays do
    let al ← if la.embedded then pure (← liftE (L.instanceSize la.elem)).2
      else pure ((Sto.ofType la.elem).align tg)
    let sz ← eltSize la.elem la.embedded
    strides := strides.push sz
    items := items.push (la.len * sz, al)
  let lay := pack items
  let ne := c.embedTypes.size
  let embeds := (List.range ne).toArray.map fun i => lay.offsets[i]!
  let arrays := (List.range c.arrays.size).toArray.map fun a => lay.offsets[ne + a]!
  -- Headers to write: local instances, and the elements of arrays of them.
  let mut inits : Array Init := #[]
  for i in [0:ne] do
    let t := c.embedTypes[i]!
    discard <| typeIndex t
    inits := inits.push { off := embeds[i]!, ty := t, count := 1, stride := 0 }
  for a in [0:c.arrays.size] do
    let la := c.arrays[a]!
    if la.embedded then
      discard <| typeIndex la.elem
      inits := inits.push { off := arrays[a]!, ty := la.elem, count := la.len, stride := strides[a]! }
  let mut spans : Array Span := #[]
  for a in [0:c.arrays.size] do
    let la := c.arrays[a]!
    if !la.embedded && Sto.ofType la.elem == .ref then
      spans := spans.push { off := arrays[a]!, count := la.len, stride := tg.ptrBytes }
  return { locals, nlr, nlw, embeds, arrays, size := roundUp lay.size (frameAlign tg), inits, spans }

/-- The composition of two permutations of one stack (`OPERM`, `WPERM`):
each takes `n` cells and leaves those of its list, numbered from the
deepest it took. The second may take more cells than the first left. -/
def composePerm (n1 : Nat) (q1 : List Nat) (n2 : Nat) (q2 : List Nat) : Nat × List Nat :=
  if n2 ≤ q1.length then
    let kept := q1.take (q1.length - n2)
    let top := q1.drop (q1.length - n2)
    (n1, kept ++ q2.map (top[·]?.getD 0))
  else
    let extra := n2 - q1.length
    let inputs := List.range extra ++ q1.map (· + extra)
    (n1 + extra, q2.map (inputs[·]?.getD 0))

/-- Merges adjacent permutations of the same stack into one, and drops
those that leave the stack as it was: three drops become one. Labels no
jump names go first, as they would keep instructions apart. -/
def mergePerms (code : Array Instr) : Array Instr := Id.run do
  let targets := code.toList.flatMap fun
    | .jump _ t => [t]
    | .tcase _ cs => cs.map (·.2)
    | _ => []
  let mut out : Array Instr := #[]
  for i in code do
    if let .label l := i then
      unless targets.contains l do continue
    match i, out.back? with
    | .op o (n2 :: _ :: q2), some (.op o' (n1 :: _ :: q1)) =>
      if (o == .operm || o == .wperm) && o == o' then
        let (n, q) := composePerm n1 q1 n2 q2
        if n ≤ 32 then
          out := out.pop
          unless q == List.range n do out := out.push (.op o (n :: q.length :: q))
          continue
      out := out.push i
    | i, _ => out := out.push i
  return out

/-- Compiles a function, or finds an identical one. -/
def addFn (fn : CFn) : GenM Nat := do
  let s ← get
  match s.fnIndex[fn]? with
  | some i => return i
  | none =>
    set { s with fns := s.fns.push fn, fnIndex := s.fnIndex.insert fn s.fns.size }
    return s.fns.size

/-- The bounds a call graph needs: cells of the object and word stacks,
return-stack entries, frame-stack bytes. -/
structure Bounds where
  os : Nat := 0
  ws : Nat := 0
  rs : Nat := 0
  fs : Nat := 0
  deriving Repr, Inhabited, DecidableEq

def Bounds.max (a b : Bounds) : Bounds :=
  { os := Nat.max a.os b.os, ws := Nat.max a.ws b.ws, rs := Nat.max a.rs b.rs,
    fs := Nat.max a.fs b.fs }

/-- The locals every path to each opcode has written (`none` where no path
reaches): a forward dataflow over the code, meeting by intersection. -/
def definitelyAssigned (ops : Array Op) (n : Nat) : Array (Option (Array Bool)) := Id.run do
  let mut at_ : Array (Option (Array Bool)) := Array.replicate ops.size none
  if ops.size == 0 then return at_
  at_ := at_.set! 0 (some (Array.replicate n false))
  let mut work : List Nat := [0]
  for _ in [0:ops.size * (n + 2) + 2] do
    match work with
    | [] => break
    | pc :: rest =>
      work := rest
      let some set := at_[pc]! | continue
      let op := ops[pc]!
      let out := match op with
        | .putLocal i _ => if i < n then set.set! i true else set
        | _ => set
      let succs := (match op with
        | .jump t | .jumpIf t | .jumpIfNot t => [t]
        | _ => []) ++ (if op.mayFallThrough pc then [pc + 1] else [])
      for t in succs do
        if t < ops.size then
          let merged := match at_[t]! with
            | none => out
            | some old => (List.range n).toArray.map fun i => old[i]! && out[i]!
          if at_[t]! != some merged then
            at_ := at_.set! t (some merged)
            work := t :: work
  return at_

/-- The labels that jumps and type cases name. -/
def jumpTargets (code : Array Instr) : List Nat :=
  code.toList.flatMap fun
    | .jump _ t => [t]
    | .tcase _ cs => cs.map (·.2)
    | _ => []

/-- The objects and words of an abstract stack. -/
def classCounts (st : AStack) : Nat × Nat :=
  st.foldl (fun (r, w) s => if classOf s == .ref then (r + 1, w) else (r, w + 1)) (0, 0)

/-- Compiles the nodes of one call graph, those `order` lists, each before
those it calls; returns the compiled function of its entry point and the
bounds it needs. -/
def genTree (nodes : Array Node) (order : Array NodeId) : GenM (Nat × Bounds) := do
  let tg ← target
  let mut nodeFn : Array (Option Nat) := Array.replicate nodes.size none
  -- The nodes a node calls first, so that its calls know their functions.
  for i in order.reverse do
    let x := nodes[i]!
    let frame ← frameOf x
    modify fun s => { s with label := x.code.ops.size }
    let ctx : NodeCtx := { x, frame, nodeFn }
    let mut code : Array Instr := #[]
    for pc in [0:x.code.ops.size] do
      if let some st := x.states[pc]?.getD none then
        let op := x.code.ops[pc]!
        let instrs ← try selOp ctx pc st op
          catch e => throw s!"in {x.code.name}, at opcode {pc} ({(repr op).pretty 60}): {e}"
        code := (code.push (.label pc)) ++ instrs
        -- Where the analysis found no way on (a call that never returns,
        -- a read of a slot nothing was ever written to), the VM would run
        -- into whatever follows: a trap stops it instead.
        if op.mayFallThrough pc && (x.states[pc + 1]?.getD none).isNone then
          code := code.push (.op .trap [])
    let stackCode := mergePerms code
    -- A word local some path reads before writing (`local x u16 end`)
    -- reads zero: such locals start at zero, as frames of bytes do. Object
    -- slots start null anyway.
    let assigned := definitelyAssigned x.code.ops frame.locals.size
    let mut zeroing : Array Instr := #[]
    for i in [0:frame.locals.size] do
      if let some slot := frame.locals[i]!.w then
        let readsUnwritten := (List.range x.code.ops.size).any fun pc =>
          match x.code.ops[pc]!, assigned[pc]? with
          | .getLocal j, some (some set) => j == i && !(set[i]?.getD false)
          | _, _ => false
        -- Zero is zero in any restricted type's canonical form.
        if readsUnwritten then zeroing := zeroing ++ #[.op .lit [0], .op .lput [Sto.int.code, slot]]
    -- Its parameters are the stack it starts with; its results, what the
    -- lowering finds at its returns.
    let entry := ((x.states[0]?.getD none).map (·.stack)).getD x.key
    let (npr, npw) := classCounts entry
    let s ← get
    let fns := s.fns
    let m := s.m
    let lin : LowerIn :=
      { tg, s0r := frame.nlr, s0w := frame.nlw, npr, npw,
        sig := fun f => match fns[f]? with
          | some g => (g.npr, g.npw, g.nrr, g.nrw)
          | none => (0, 0, 0, 0)
        frame := fun f => match fns[f]? with
          | some g => g.frameSize != 0
          | none => false
        ext := fun e => match m.externs[e]? with
          | some ex => (ex.params.toList.map (Sto.ofType · == .ref),
                        ex.results.toList.map (Sto.ofType · == .ref))
          | none => ([], [])
        framed := frame.size != 0
        targets := jumpTargets stackCode
        expect := fun l => if l < x.code.ops.size then
            (x.states[l]?.getD none).map (classCounts ·.stack)
          else none
        rets := x.ret.map classCounts }
    let rf ← match lower lin (zeroing ++ stackCode) with
      | .ok rf => pure rf
      | .error e => throw s!"in {x.code.name}: {e}"
    -- The code of small callees instead of their calls (Opt.lean), then
    -- what that and lowering leave cleaned up.
    let callee (g : Nat) : Option Inlinee := match fns[g]? with
      | some cf =>
        if cf.frameSize == 0 && inlineSize cf.code ≤ inlineLimit then
          some { code := cf.code, nr := cf.nr, nw := cf.nw }
        else none
      | none => none
    let (inlined, nr, nw) := inlineCalls callee rf.code rf.nr rf.nw
    let counts (ps : List Bool) : Nat × Nat := (ps.countP id, ps.length - ps.countP id)
    let sg : Sigs :=
      { call := lin.sig,
        ext := fun e => let (ps, rs) := lin.ext e; let (a, b) := counts ps; let (c, d) := counts rs
                        (a, b, c, d),
        rets := (rf.nrr, rf.nrw) }
    let regCode := optimize sg inlined nr nw
    let (nr, nw) := windows sg regCode (npr, npw)
    let f ← addFn { name := x.code.name, code := regCode, nr, nw, npr, npw,
                    nrr := rf.nrr, nrw := rf.nrw, frameSize := frame.size,
                    inits := frame.inits, spans := frame.spans }
    nodeFn := nodeFn.set! i (some f)
  -- Bounds, along the call chains from the entry point, callers first (a
  -- callee was compiled before any function that calls it, so it has the
  -- lower index): where each function's windows start at most, which is
  -- where a caller's starts plus the slot of its call's first argument;
  -- how deep it is called; and the bytes of the frames under it.
  let fns := (← get).fns
  let n := fns.size
  let rootFn := ((order[0]?.bind (nodeFn[·]!)).getD 0)
  let mut baseR : Array Nat := Array.replicate n 0
  let mut baseW : Array Nat := Array.replicate n 0
  let mut depth : Array Nat := Array.replicate n 0
  let mut frames : Array Nat := Array.replicate n 0
  let mut live : Array Bool := Array.replicate n false
  let mut b : Bounds := {}
  if rootFn < n then
    live := live.set! rootFn true
    depth := depth.set! rootFn 1
    frames := frames.set! rootFn fns[rootFn]!.frameSize
  for j in (List.range (rootFn + 1)).reverse do
    unless live[j]?.getD false do continue
    let f := fns[j]!
    b := b.max { os := baseR[j]! + f.nr, ws := baseW[j]! + f.nw, rs := depth[j]!, fs := frames[j]! }
    for ins in f.code do
      if let .i o [.r br, .w bw, _, .fnAt g] _ := ins then
        if (o == .call || o == .callf) && g < n then
          live := live.set! g true
          baseR := baseR.set! g (Nat.max baseR[g]! (baseR[j]! + br))
          baseW := baseW.set! g (Nat.max baseW[g]! (baseW[j]! + bw))
          depth := depth.set! g (Nat.max depth[g]! (depth[j]! + 1))
          frames := frames.set! g (Nat.max frames[g]! (frames[j]! + fns[g]!.frameSize))
  return (rootFn, b)

/-- A compiled program, ready to be written as C. -/
structure Program where
  m : Machine
  L : Layouts
  /-- Each entry point, by name, and its compiled function. -/
  entries : Array (String × Nat)
  fns : Array CFn
  /-- The opcodes the program uses, in the order that numbers them. -/
  used : Array RO
  /-- The register code, in 32-bit words. -/
  code : Array UInt32
  /-- Where each function starts in `code`, in words. -/
  offsets : Array Nat
  /-- Where code inlined from another function starts, and where the code
  around it goes on, by offset, with the function the code is from; for
  errors, which name it. -/
  origins : Array (Nat × Nat)
  consts : Array Const
  /-- The descriptor table: every type with instances at run time, and the
  types of `CONST`s. -/
  types : Array TypeId
  image : Image
  bounds : Bounds
  deriving Inhabited

/-- The types that values inside static objects denote. -/
def typeValues (slots : Array Slot) : List TypeId :=
  slots.toList.filterMap fun | some (.type t) => some t | _ => none

/-- Adds to the descriptor table the types of the static objects, the
string type (`print` needs it), and the types embedded in the types already
there, until nothing is added. -/
def closeTypes (img : Image) : GenM Unit := do
  let m := (← get).m
  for a in img.objs do
    match ← liftE (m.heap.get a) with
    | .struct t fields _ _ =>
      discard <| typeIndex t
      for t' in typeValues fields do discard <| typeIndex t'
    | .array t _ | .arena t _ => discard <| typeIndex t
    | .chunk slots => for t' in typeValues slots do discard <| typeIndex t'
    | .bytes _ => pure ()
  discard <| typeIndex m.strType
  let L := (← get).L
  let mut i := 0
  for _ in [0:m.types.infos.size + 1] do
    let ts := (← get).types
    if h : i < ts.size then
      if (L.struct? ts[i]).isSome then
        for (_, et, _, _) in ← liftE (L.embedded ts[i]) do discard <| typeIndex et
      -- An array of instances: make initialises them from their descriptor.
      if let .array e true := (m.types.get ts[i]).kind then discard <| typeIndex e
      i := i + 1
    else break

/-- Compiles the analysed call graphs of a program's entry points. -/
def generate (entries : Array (String × Analysis.Result)) : Except String Program := do
  let some (_, r0) := entries[0]? | throw "no entry point to compile"
  let m := r0.m
  checkTarget m.target
  let L := Layouts.make m.target m.types
  let go : GenM (Array (String × Nat) × Bounds) := do
    let mut out := #[]
    let mut b : Bounds := {}
    for (name, r) in entries do
      let (f, bt) ← genTree r.nodes r.order
      out := out.push (name, f)
      b := b.max bt
    return (out, b)
  let withData : GenM ((Array (String × Nat) × Bounds) × Image) := do
    let r ← go
    let objs := (← get).consts.toList.filterMap fun (c : Const) =>
      match c with
      | .obj a => some a
      | .desc _ => none
    let img ← liftE (Image.collect m objs)
    closeTypes img
    return (r, img)
  let (((roots, bounds), image), s) ← withData.run { m, L }
  -- Jumps take their long forms where they must, then the opcodes left are
  -- numbered, in the order of `RO.all`.
  let fns ← s.fns.mapM fun f => do
    let asm : Array (RInstr × Nat × List UInt32) ← assembleR RO.rank f.code
    return { f with code := asm.map (·.1) }
  let used := (RO.all.filter fun o => fns.any fun f => f.code.any (·.op? == some o)).toArray
  unless used.size ≤ 256 do throw s!"the program uses {used.size} opcodes: the VM numbers 256"
  let num (o : RO) : Nat := (used.findIdx? (· == o)).getD 0
  -- Where each function starts, then its words, calls knowing where.
  let mut offsets := #[]
  let mut at_ := 0
  for f in fns do
    offsets := offsets.push at_
    at_ := at_ + (f.code.map RInstr.length).foldl (· + ·) 0
  let fnOff (g : Nat) : Nat := offsets[g]?.getD 0
  let mut code : Array UInt32 := #[]
  let mut points : Array (Nat × Nat) := #[]
  for fi in [0:fns.size] do
    let base := offsets[fi]!
    let fend := base + (fns[fi]!.code.map RInstr.length).foldl (· + ·) 0
    -- The functions whose code is inlined around the instruction, inner
    -- first. A point at the function's end is the next one's start.
    let mut inside : List Nat := []
    for (ins, off, ws) in ← assembleR num fns[fi]!.code fnOff do
      match ins with
      | .inl g =>
        inside := g :: inside
        if base + off < fend then points := points.push (base + off, g)
      | .inlEnd =>
        inside := inside.tail
        if base + off < fend then points := points.push (base + off, inside.head?.getD fi)
      | _ => pure ()
      for w in ws do code := code.push w
  -- Of the points at one offset, the last says what follows.
  let origins := (List.range points.size).toArray.filterMap fun i =>
    if (points[i + 1]?.map fun (o : Nat × Nat) => o.1) == some points[i]!.1 then none
    else some points[i]!
  return { m, L, entries := roots, fns, used, code, offsets, origins, consts := s.consts,
           types := s.types, image, bounds }

end T1k.Gen
