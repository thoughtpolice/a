-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import Std.Data.HashMap
import Std.Data.HashSet
import T1k.Analysis.Domain
import T1k.Kernel

/-!
# The flow analysis

Runs the functions reachable from an entry point on abstract values
(`T1k.Analysis.Domain`) and rejects the program unless every run is free
of the errors the compiler promises to rule out:

* a call with no single most precise function, for some combination of
  the types its arguments may have;
* an accessor applied to a type that does not extend its owner, or extends
  it ambiguously;
* a local read before it is written;
* stacks of different depths, or a restricted type with anything else,
  meeting at a jump target;
* a write to a static object, or through a read-only reference;
* a reference to a frame object stored where it would outlive the frame,
  or returned from it;
* recursion beyond a bounded depth (the call tree must be finite);
* an operation that only exists at interpretation time (creating types,
  reading source), or a heap allocation on a target without a heap.

**The call tree.** Every call of a function from a call site of a call node
is a node of its own, analysed with the stack it receives; a function is
therefore analysed once per path from the entry point, which makes every
function generic. A node has an abstract state for each opcode, the stack
and the locals, and the analysis is a worklist over (node, opcode) pairs:
an opcode is processed again whenever its state grows. A call looks at
every combination of the types its arguments may have, resolves each, and
enters each target with the stack narrowed to the types that lead to it.
A node's return stack flows back to the opcode after its call site, with
the caller's locals of that moment.

**The abstract heap.** Objects are summarised by type and region: the
fields of every `foo` allocated at one site share one abstract slot each,
and so do the elements of every array of `T` stored in one region. An array
view records which storage regions it may designate, and whether it may
only read them. Reading an abstract cell
registers the reader, which is processed again when the cell grows. Static
objects (created while interpreting) are summarised from their actual
contents the first time a constant refers to them.

Ported from `CCNode.cs`, `CCStack.cs`, `CCLocals.cs` and `CCStruct.cs` of
the T1 bootstrap (© 2019 Thomas Pornin, MIT; see `LICENSE-T1.md`), with the
defects of `docs/t1-review.md` section 4 fixed: field contents are
recorded and their readers updated (14), escapes into heap and static
objects are caught (15), writes to static objects are refused (16), local
arrays are not strongly updated (17: their elements are checked at run
time, like array elements), and `make` leaves its array on the stack (18).
-/

namespace T1k.Analysis

/-- The abstract stack, top first. -/
abbrev AStack := List ASet

structure State where
  stack : AStack
  locals : Array ASet
  /-- Whether each local may still be uninitialized. -/
  uninit : Array Bool
  deriving DecidableEq, Inhabited

/-- Cells of the abstract heap. -/
inductive Key
  /-- Field `i` of the `ty` instances of a region. -/
  | field (ty : TypeId) (r : Region) (i : Nat)
  /-- Elements of the arrays of references to `elem` stored in a region. -/
  | elems (elem : TypeId) (r : Region)
  /-- Storage of the array views of type `ty` of a region: values whose type
  is the array type and whose region is where the elements are. -/
  | view (ty : TypeId) (r : Region)
  deriving DecidableEq, Hashable, Repr

/-- The same cell in another region. -/
def Key.at : Key → Region → Key
  | .field t _ i, r => .field t r i
  | .elems e _, r => .elems e r
  | .view t _, r => .view t r

structure Node where
  fn : FnId
  code : Code
  parent : Option NodeId
  /-- The call site: caller node and the index of the call opcode. -/
  site : Option (NodeId × Nat)
  states : Array (Option State)
  /-- The stacks the node returns, merged. -/
  ret : Option AStack := none
  /-- Child nodes by (call opcode index, function). -/
  children : Array ((Nat × FnId) × NodeId) := #[]
  deriving Inhabited

structure AState where
  m : Machine
  nodes : Array Node := #[]
  cells : Std.HashMap Key ASet := {}
  readers : Std.HashMap Key (Array (NodeId × Nat)) := {}
  queue : Array (NodeId × Nat) := #[]
  queued : Std.HashSet (NodeId × Nat) := {}
  walked : Std.HashSet Addr := {}
  steps : Nat := 0

abbrev AM := StateT AState (Except String)

/-- How many times a function may appear among the ancestors of a node:
bounded recursion is tolerated (over nested structures of decreasing types),
unbounded recursion makes the call tree infinite. -/
def recursionLimit : Nat := 5

/-- The most opcode visits before giving up. -/
def stepLimit : Nat := 2000000

def State.join (ts : Types) (a b : State) : Except String State := do
  unless a.stack.length == b.stack.length do
    throw s!"stack depths differ where paths meet ({a.stack.length} and {b.stack.length})"
  let stack ← (a.stack.zip b.stack).mapM fun (x, y) => ASet.join ts x y
  let locals ← (a.locals.zip b.locals).mapM fun (x, y) => ASet.join ts x y
  return { stack, locals, uninit := (a.uninit.zip b.uninit).map fun (x, y) => x || y }

/-- Resolves a call by name for every combination of argument types, and
narrows the stack for each target. The code generator uses it too. -/
def resolveCallIn (m : Machine) (name : String) (st : AStack) :
    Except String (Array (FnId × AStack)) := do
  let regs := m.registry.get name
  if regs.isEmpty then throw s!"no such function: {name}"
  let k := Nat.min (Dispatch.maxArity regs) st.length
  let top := (st.take k).toArray.reverse   -- bottom first, as Dispatch wants
  let combos : List (List TypeId) :=
    top.toList.foldr (fun s acc => s.types.toList.flatMap fun t => acc.map (t :: ·)) [[]]
  let mut targets : Array (FnId × Array (Array TypeId)) := #[]
  for combo in combos do
    let f ← Dispatch.resolve m.types name regs combo.toArray
    let idx := targets.findIdx? (·.1 == f)
    match idx with
    | some i =>
      let (_, sets) := targets[i]!
      targets := targets.set! i (f, (sets.zip combo.toArray).map fun (s, t) =>
        if s.contains t then s else s.push t)
    | none => targets := targets.push (f, combo.toArray.map (#[·]))
  return targets.map fun (f, sets) =>
    -- sets[j] is for top[j]; the stack's slot i from the top is top[k-1-i].
    let narrowed := (List.range st.length).map fun i =>
      let s := st[i]!
      if i < k then
        let allowed := sets[k - 1 - i]!
        ({ vals := s.vals.filter (allowed.contains ·.ty) } : ASet)
      else s
    (f, narrowed)


namespace AM

def types : AM Types := do return (← get).m.types

def tname (t : TypeId) : AM String := do return (← types).name t

def fail {α : Type} (msg : String) : AM α := throw msg

def liftE {α : Type} : Except String α → AM α
  | .ok a => pure a
  | .error e => throw e

/-- The union of two sets, or the forbidden-merge error. -/
def join (a b : ASet) : AM ASet := do liftE (ASet.join (← types) a b)

def node (n : NodeId) : AM Node := do
  match (← get).nodes[n]? with
  | some x => return x
  | none => fail s!"invalid node {n}"

def setNode (n : NodeId) (x : Node) : AM Unit :=
  modify fun s => { s with nodes := s.nodes.set! n x }

def enqueue (n : NodeId) (pc : Nat) : AM Unit := do
  let s ← get
  unless s.queued.contains (n, pc) do
    set { s with queue := s.queue.push (n, pc), queued := s.queued.insert (n, pc) }

/-- Whether node `a` is `n` or one of its ancestors. -/
def isAncestor (a n : NodeId) : AM Bool := do
  let mut cur : Option NodeId := some n
  for _ in [0:(← get).nodes.size + 1] do
    match cur with
    | none => return false
    | some c =>
      if c == a then return true
      cur := (← node c).parent
  return false

def outlivesM (a b : Region) : AM Bool := do
  match a.owner?, b.owner? with
  | some n, some m => isAncestor n m
  | _, _ => return outlives (fun _ _ => true) a b

/-! ## The abstract heap -/

def readCell (k : Key) (reader : NodeId × Nat) : AM ASet := do
  let s ← get
  let rs := s.readers.getD k #[]
  unless rs.contains reader do
    set { s with readers := s.readers.insert k (rs.push reader) }
  return (← get).cells.getD k {}

def joinCell (k : Key) (v : ASet) : AM Unit := do
  let s ← get
  let old := s.cells.getD k {}
  let new ← join old v
  if new != old then
    set { s with cells := s.cells.insert k new }
    for (n, pc) in s.readers.getD k #[] do enqueue n pc

/-- The element type of an array type. -/
def elemOf (t : TypeId) : AM TypeId := do
  match ((← types).get t).kind with
  | .array e _ => return e
  | _ => fail s!"{← tname t} is not an array type"

/-- Records the initial contents of a new object of type `t` in region `r`:
fields of restricted types start at zero or false, the rest uninitialized
(which reads check at run time); embedded instances likewise. -/
def initObject (t : TypeId) (r : Region) : AM Unit := do go ((← types).infos.size + 1) t
where
  go : Nat → TypeId → AM Unit
    | 0, _ => pure ()
    | fuel + 1, t => do
      let info := (← types).get t
      for e in info.elts do
        match e.kind with
        | .field ft => if restricted ft then joinCell (.field t r e.off) (.ofType ft)
        | .fields _ ft => if restricted ft then joinCell (.elems ft r) (.ofType ft)
        | .embed et _ | .embeds _ et => go fuel et

/-- The cells that hold the elements of an instance of `t`, at region
`value` (`Key.at` moves them): its fields, the elements of its embedded
arrays, those of the instances it embeds, and for an embedded array
instance, its view. -/
def partKeys (t : TypeId) : AM (Array Key) := do go ((← types).infos.size + 1) t
where
  go : Nat → TypeId → AM (Array Key)
    | 0, _ => pure #[]
    | fuel + 1, t => do
      let ts ← types
      if ts.isArray t then return #[.view t .value]
      let mut out := #[]
      for e in (ts.get t).elts do
        match e.kind with
        | .field _ => out := out.push (.field t .value e.off)
        | .fields _ ft => out := out.push (.elems ft .value)
        | .embed et _ | .embeds _ et => out := out ++ (← go fuel et)
      return out

/-- The abstract value of a concrete value, without looking inside objects. -/
def shallow (v : Value) : AM AVal := do
  match v with
  | .ref a ro => return { ty := ← liftE ((← get).m.heap.typeOf a), region := .static, ro }
  | .type t => return { ty := TypeId.type, ofType := some t }
  | .int n => return { ty := TypeId.int, lit := some n }
  | v => return { ty := v.basicType?.getD TypeId.object }

/-- Records the contents of the static objects reachable from an address,
each once: a depth-first walk with an explicit stack, whose fuel (the square
of the number of objects) bounds the pushes, as each object is processed at
most once and pushes at most one entry per reference it holds. -/
def walk (a : Addr) : AM Unit := do
  let m := (← get).m
  let n := m.heap.objs.size
  let mut todo : List Addr := [a]
  for _ in [0:n * n + 1] do
    match todo with
    | [] => return
    | a :: rest =>
      todo := rest
      if (← get).walked.contains a then continue
      modify fun s => { s with walked := s.walked.insert a }
      let record (k : Key) (x : Value) : AM (List Addr) := do
        joinCell k (.single (← shallow x))
        return match x with | .ref r _ => [r] | _ => []
      match ← liftE (m.heap.get a) with
      | .struct t fields embeds arrays =>
        for i in [0:fields.size] do
          if let some x := fields[i]! then todo := (← record (.field t .static i) x) ++ todo
        todo := embeds.toList ++ todo
        for e in (m.types.get t).elts do
          match e.kind with
          | .fields _ ft =>
            for x in ← liftE (m.heap.chunkSlots arrays[e.off]!) do
              if let some x := x then todo := (← record (.elems ft .static) x) ++ todo
          | .embeds _ _ =>
            for x in ← liftE (m.heap.chunkSlots arrays[e.off]!) do
              if let some (.ref i _) := x then todo := i :: todo
          | _ => pure ()
      | .array t view =>
        if let some v := view then
          joinCell (.view t .static) (.single { ty := t, region := .static })
          let e ← match (m.types.get t).kind with
            | .array e _ => pure e
            | _ => fail "array without element type"
          for x in ← liftE (m.heap.chunkSlots v.chunk) do
            if let some x := x then todo := (← record (.elems e .static) x) ++ todo
      | .chunk _ | .arena .. => pure ()
  fail "static data walk did not finish"

/-- The abstract value of a concrete one; objects are summarised as static,
with their contents recorded the first time. -/
def absValue (v : Value) : AM AVal := do
  if let .ref a _ := v then walk a
  shallow v

/-! ## States and nodes -/

/-- Merges a state into an opcode's, queueing the opcode if it grew. -/
def propagate (n : NodeId) (pc : Nat) (st : State) : AM Unit := do
  let x ← node n
  let old := x.states[pc]?.getD none
  let new ← match old with
    | none => pure st
    | some o => liftE (State.join (← types) o st)
  if old != some new then
    setNode n { x with states := x.states.set! pc (some new) }
    enqueue n pc

/-- The node for a call of `f` from opcode `pc` of node `n`, created (and
its frame objects recorded) if new. -/
def child (n : NodeId) (pc : Nat) (f : FnId) (c : Code) : AM NodeId := do
  let x ← node n
  if let some (_, k) := x.children.find? (·.1 == (pc, f)) then return k
  -- Recursion: count the ancestors running the same function.
  let mut count := 0
  let mut cur : Option NodeId := some n
  for _ in [0:(← get).nodes.size + 1] do
    match cur with
    | none => break
    | some a =>
      let y ← node a
      if y.fn == f then count := count + 1
      cur := y.parent
  if count ≥ recursionLimit then
    fail s!"unbounded recursion through {c.name} (the call tree must be finite)"
  let k := (← get).nodes.size
  let fresh : Node := { fn := f, code := c, parent := some n, site := some (n, pc),
                        states := Array.replicate c.ops.size none }
  modify fun s => { s with nodes := s.nodes.push fresh }
  setNode n { x with children := x.children.push ((pc, f), k) }
  let ne := c.embedTypes.size
  for i in [0:ne] do initObject c.embedTypes[i]! (.frame k i)
  for a in [0:c.arrays.size] do
    let la := c.arrays[a]!
    let r := Region.frame k (ne + a)
    if la.embedded then initObject la.elem r
    else if restricted la.elem then joinCell (.elems la.elem r) (.ofType la.elem)
  return k

/-- The state on entry of a function with a given stack. -/
def entryState (c : Code) (stack : AStack) : State :=
  { stack,
    locals := c.localTypes.map fun t => if restricted t then .ofType t else {},
    uninit := c.localTypes.map fun t => !restricted t }

/-! ## Opcodes -/

def pop (st : AStack) : AM (ASet × AStack) :=
  match st with
  | x :: rest => pure (x, rest)
  | [] => fail "stack underflow"

def expectOnly (s : ASet) (t : TypeId) : AM Unit := do
  for v in s.vals do
    unless v.ty == t do fail s!"expected a {← tname t}, may get a {← tname v.ty}"

/-- The single integer constant of a set, for `pick` and `roll`. -/
def constInt (s : ASet) : AM Nat := do
  match s.vals.toList with
  | [{ ty, lit := some k, .. }] =>
    if ty == TypeId.int && k ≥ 0 then return k.toNat
    else fail "pick and roll need a non-negative constant depth"
  | _ => fail "pick and roll need a constant depth in compiled code"

def needsHeap (what : String) : AM Unit := do
  unless (← get).m.target.heap do
    fail s!"{what} allocates on the heap, and the target has none"

/-- The heap region of what opcode `pc` of node `n` allocates. -/
def site (n pc : Nat) : AM Region := do return .heap (← node n).fn pc

/-- A string made by compiled code at an allocation site: a heap array of
bytes, whose view and elements are recorded like those of any array `make`
fills. -/
def newString (what : String) (n pc : Nat) : AM ASet := do
  needsHeap what
  let t := (← get).m.strType
  let u8 := TypeId.ofKind .u8
  let r ← site n pc
  joinCell (.view t r) (.single { ty := t, region := r })
  joinCell (.elems u8 r) (.ofType u8)
  return .single { ty := t, region := r }

/-- The instances an accessor of `owner` reaches from the values of `s`:
each must extend `owner` unambiguously; the part keeps the region and the
capability. -/
def parts (s : ASet) (owner : TypeId) : AM (Array (Region × Bool)) := do
  let ts ← types
  s.vals.mapM fun v => do
    match ts.extPath v.ty owner with
    | .ok _ => pure (v.region, v.ro)
    | .error e => fail e

/-- Checks a write of the values `v` into an object of region `r`, reached
with capability `ro`. -/
def checkWrite (r : Region) (ro : Bool) (v : ASet) (what : String) : AM Unit := do
  if r == .static then fail s!"write to {what} of a static object, which is read-only"
  if ro then fail s!"write to {what} through a read-only reference"
  for x in v.vals do
    unless ← outlivesM x.region r do
      fail s!"a reference to a local instance ({x.region}) may escape into {what} ({r})"

/-- Abstract semantics of a primitive: the stack after it, or `none` when it
does not return. -/
def prim (n pc : Nat) (st : AStack) (p : Prim) : AM (Option AStack) := do
  let me := (n, pc)
  let ty (t : TypeId) : ASet := .ofType t
  let popN (k : Nat) (st : AStack) : AM AStack := do
    if st.length < k then fail "stack underflow"
    return st.drop k
  match p with
  | .dup => let (a, r) ← pop st; return some (a :: a :: r)
  | .drop => return some (← pop st).2
  | .swap => let (b, r) ← pop st; let (a, r) ← pop r; return some (a :: b :: r)
  | .over => let (b, r) ← pop st; let (a, r) ← pop r; return some (a :: b :: a :: r)
  | .rot => do
    let (c, r) ← pop st; let (b, r) ← pop r; let (a, r) ← pop r
    return some (a :: c :: b :: r)
  | .nrot => do
    let (c, r) ← pop st; let (b, r) ← pop r; let (a, r) ← pop r
    return some (b :: a :: c :: r)
  | .pick => do
    let (k, r) ← pop st
    let k ← constInt k
    match r[k]? with
    | some x => return some (x :: r)
    | none => fail "stack underflow"
  | .roll => do
    let (k, r) ← pop st
    let k ← constInt k
    match r[k]? with
    | some x => return some (x :: r.eraseIdx k)
    | none => fail "stack underflow"
  | .eq | .ne => return some (ty TypeId.bool :: (← popN 2 st))
  | .bnot => return some (ty TypeId.bool :: (← popN 1 st))
  | .band | .bor | .bxor | .beqv => return some (ty TypeId.bool :: (← popN 2 st))
  | .intBin _ | .intShift _ => return some (ty TypeId.int :: (← popN 2 st))
  | .intUn _ => return some (ty TypeId.int :: (← popN 1 st))
  | .intCmp _ => return some (ty TypeId.bool :: (← popN 2 st))
  | .intDivMod => return some (ty TypeId.int :: ty TypeId.int :: (← popN 2 st))
  | .wordBin k _ | .wordShift k _ => return some (ty (TypeId.ofKind k) :: (← popN 2 st))
  | .wordUn k _ => return some (ty (TypeId.ofKind k) :: (← popN 1 st))
  | .wordCmp _ _ => return some (ty TypeId.bool :: (← popN 2 st))
  | .wordCount _ _ => return some (ty TypeId.int :: (← popN 1 st))
  | .wordDivMod k =>
    return some (ty (TypeId.ofKind k) :: ty (TypeId.ofKind k) :: (← popN 2 st))
  | .mulX k =>
    match k.wide? with
    | some w => return some (ty (TypeId.ofKind w) :: (← popN 2 st))
    | none => fail "no widening multiplication for 64-bit types"
  | .mulHL k =>
    return some (ty (TypeId.ofKind k.unsigned) :: ty (TypeId.ofKind k) :: (← popN 2 st))
  | .conv _ dst =>
    return some (ty (dst.map TypeId.ofKind |>.getD TypeId.int) :: (← popN 1 st))
  | .pushType t => return some (.single { ty := TypeId.type, ofType := some t } :: st)
  | .new => do
    let (s, r) ← pop st
    let mut out : ASet := {}
    for v in s.vals do
      let some t := v.ofType | fail "new on a type not known at compile time"
      let ts ← types
      if ts.isBasic t then fail s!"cannot instantiate {ts.name t}"
      if (ts.get t).state != .closed then fail s!"type {ts.name t} is not defined"
      needsHeap "new"
      let r ← site n pc
      initObject t r
      out := out.insert { ty := t, region := r }
    return some (out :: r)
  | .toString => return some ((← newString "building a string" n pc) :: (← popN 1 st))
  | .typeOf => do
    let (s, r) ← pop st
    return some ({ vals := (s.types.map fun t => ({ ty := TypeId.type, ofType := some t } : AVal)).qsort (· < ·) } :: r)
  | .isSubtype => return some (ty TypeId.bool :: (← popN 2 st))
  | .arrayType _ | .subtype | .closeType => fail "types cannot be created or changed in compiled code"
  | .fieldGet owner off => do
    let (o, r) ← pop st
    let mut out : ASet := {}
    for (reg, ro) in ← parts o owner do
      out ← join out ((← readCell (.field owner reg off) me).through ro)
    return if out.isEmpty then none else some (out :: r)
  | .fieldPut owner off => do
    let (o, r) ← pop st; let (v, r) ← pop r
    for (reg, ro) in ← parts o owner do
      checkWrite reg ro v s!"field {(← types).eltName owner off false}"
      joinCell (.field owner reg off) v
    return some r
  | .fieldClear owner off _ => do
    let (o, r) ← pop st
    for (reg, ro) in ← parts o owner do
      checkWrite reg ro {} s!"field {(← types).eltName owner off false}"
    return some r
  | .fieldTest owner _ => do
    let (o, r) ← pop st
    discard <| parts o owner
    return some (ty TypeId.bool :: r)
  | .embedRef owner off => do
    let (o, r) ← pop st
    let et ← embedType owner off
    let regs ← parts o owner
    return some (instances et regs :: r)
  | .fieldsGet owner arr => do
    let (o, r) ← pop st; let (_, r) ← pop r
    let ft ← fieldsType owner arr
    let mut out : ASet := {}
    for (reg, ro) in ← parts o owner do
      out ← join out ((← readCell (.elems ft reg) me).through ro)
    return if out.isEmpty then none else some (out :: r)
  | .fieldsPut owner arr => do
    let (o, r) ← pop st; let (_, r) ← pop r; let (v, r) ← pop r
    let ft ← fieldsType owner arr
    for (reg, ro) in ← parts o owner do
      checkWrite reg ro v s!"an element of field {(← types).eltName owner arr true}"
      joinCell (.elems ft reg) v
    return some r
  | .fieldsClear owner arr _ => do
    let (o, r) ← pop st; let (_, r) ← pop r
    for (reg, ro) in ← parts o owner do
      checkWrite reg ro {} s!"an element of field {(← types).eltName owner arr true}"
    return some r
  | .fieldsTest owner _ => do
    let (o, r) ← pop st; let (_, r) ← pop r
    discard <| parts o owner
    return some (ty TypeId.bool :: r)
  | .embedsRef owner arr => do
    let (o, r) ← pop st; let (_, r) ← pop r
    let et ← fieldsType owner arr
    let regs ← parts o owner
    return some (instances et regs :: r)
  | .arrayView owner _ aty => do
    let (o, r) ← pop st; let (d, r) ← pop r
    let regs ← parts o owner
    for (dreg, dro) in ← parts d aty do
      checkWrite dreg dro {} s!"an array view of {← tname aty}"
      for (reg, ro) in regs do
        checkStorage reg dreg
        joinCell (.view aty dreg) (.single { ty := aty, region := reg, ro })
    return some r
  | .arrMake t => do
    let (a, r) ← pop st; let (_, r) ← pop r
    needsHeap "make"
    let e ← elemOf t
    let embedded := match ((← types).get t).kind with | .array _ emb => emb | _ => false
    for (reg, ro) in ← parts a t do
      checkWrite reg ro {} s!"an array view of {← tname t}"
      -- The elements go where the view is, if it is on the heap.
      let sto ← match reg with
        | .heap .. => pure reg
        | _ => site n pc
      if embedded then initObject e sto
      else if restricted e then joinCell (.elems e sto) (.ofType e)
      joinCell (.view t reg) (.single { ty := t, region := sto })
    return some (a :: r)
  | .arrSub t => do
    let (d, r) ← pop st; let (s, r) ← pop r; let (_, r) ← pop r; let (_, r) ← pop r
    let mut stores : ASet := {}
    for (sreg, sro) in ← parts s t do
      stores ← join stores ((← readCell (.view t sreg) me).through sro)
    for (dreg, dro) in ← parts d t do
      checkWrite dreg dro {} s!"an array view of {← tname t}"
      for x in stores.vals do checkStorage x.region dreg
      joinCell (.view t dreg) stores
    return some r
  | .arrCopy t => do
    let (d, r) ← pop st; let (s, r) ← pop r
    let e ← elemOf t
    let embedded := match ((← types).get t).kind with | .array _ emb => emb | _ => false
    -- The storage the elements come from, with what it may be read as.
    let mut srcs : Array (Region × Bool) := #[]
    for (reg, ro) in ← parts s t do
      for x in (← readCell (.view t reg) me).vals do srcs := srcs.push (x.region, ro || x.ro)
    let keys ← if embedded then partKeys e else pure #[Key.elems e .value]
    for (reg, ro) in ← parts d t do
      for x in (← readCell (.view t reg) me).vals do
        for k in keys do
          let mut v : ASet := {}
          for (sreg, sro) in srcs do v ← join v ((← readCell (k.at sreg) me).through sro)
          checkWrite x.region (ro || x.ro) v s!"an element of {← tname t}"
          joinCell (k.at x.region) v
    return some r
  | .arrIsInit t => do let (a, r) ← pop st; discard <| parts a t; return some (ty TypeId.bool :: r)
  | .arrLength t => do let (a, r) ← pop st; discard <| parts a t; return some (ty TypeId.int :: r)
  | .arrGet t | .arrRef t => do
    let (a, r) ← pop st; let (_, r) ← pop r
    let e ← elemOf t
    let embedded := match p with | .arrRef _ => true | _ => false
    let mut out : ASet := {}
    for (reg, ro) in ← parts a t do
      for x in (← readCell (.view t reg) me).vals do
        if embedded then out := out.insert { ty := e, region := x.region, ro := ro || x.ro }
        else out ← join out ((← readCell (.elems e x.region) me).through (ro || x.ro))
    return if out.isEmpty then none else some (out :: r)
  | .arrPut t => do
    let (a, r) ← pop st; let (_, r) ← pop r; let (v, r) ← pop r
    let e ← elemOf t
    for (reg, ro) in ← parts a t do
      for x in (← readCell (.view t reg) me).vals do
        checkWrite x.region (ro || x.ro) v s!"an element of {← tname t}"
        joinCell (.elems e x.region) v
    return some r
  | .arrClear t => do
    let (a, r) ← pop st; let (_, r) ← pop r
    for (reg, ro) in ← parts a t do
      for x in (← readCell (.view t reg) me).vals do
        checkWrite x.region (ro || x.ro) {} s!"an element of {← tname t}"
    return some r
  | .arrIsEltInit t => do
    let (a, r) ← pop st; let (_, r) ← pop r
    discard <| parts a t
    return some (ty TypeId.bool :: r)
  | .strConcat => return some ((← newString "string concatenation" n pc) :: (← popN 2 st))
  | .readonly | .freeze => let (s, r) ← pop st; return some (s.readonly :: r)
  | .newIn => do
    let (a, r) ← pop st; let (s, r) ← pop r
    let mut out : ASet := {}
    for reg in ← arenas a do
      for v in s.vals do
        let some t := v.ofType | fail "new-in on a type not known at compile time"
        let ts ← types
        if ts.isBasic t || ts.isArena t then fail s!"cannot instantiate {ts.name t} in an arena"
        if (ts.get t).state != .closed then fail s!"type {ts.name t} is not defined"
        initObject t reg
        out := out.insert { ty := t, region := reg }
    return some (out :: r)
  | .arrMakeIn t => do
    let (ar, r) ← pop st; let (a, r) ← pop r; let (_, r) ← pop r
    let e ← elemOf t
    let embedded := match ((← types).get t).kind with | .array _ emb => emb | _ => false
    let regs ← arenas ar
    for (reg, ro) in ← parts a t do
      checkWrite reg ro {} s!"an array view of {← tname t}"
      for sto in regs do
        checkStorage sto reg
        if embedded then initObject e sto
        else if restricted e then joinCell (.elems e sto) (.ofType e)
        joinCell (.view t reg) (.single { ty := t, region := sto })
    return some (a :: r)
  | .arenaType => fail "types cannot be created or changed in compiled code"
  | .copy t => do
    let (d, r) ← pop st; let (s, r) ← pop r
    let srcs ← parts s t
    let keys ← partKeys t
    for (dreg, dro) in ← parts d t do
      for k in keys do
        let mut v : ASet := {}
        for (sreg, sro) in srcs do v ← join v ((← readCell (k.at sreg) me).through sro)
        checkWrite dreg dro v s!"a copy of {← tname t}"
        joinCell (k.at dreg) v
    return some r
  | .fail => return none
  | .print | .println | .writeByte => return some (← popN 1 st)
  | .readByte => return some (ty (TypeId.ofKind .u8) :: st)
  | .atEof => return some (ty TypeId.bool :: st)
  | .yield => return some st
  | .callExtern i arity => do
    let some e := (← get).m.externs[i]? | fail "invalid extern"
    let rest ← popN arity st
    return some (e.results.toList.reverse.map ty ++ rest)
  | .slotGet .. | .slotPut .. | .chunkGet .. | .chunkPut .. | .chunkView .. =>
    fail "locals of an automatic context are not part of compiled code"
  | .interpStep .. | .nestedDone | .startFunction .. | .native _ =>
    fail "interpreter primitives cannot be compiled"
where
  /-- The regions of what is allocated in the arenas of a set: each must be
  a local instance (a frame object) that may be written. -/
  arenas (s : ASet) : AM (Array Region) := do
    let mut out := #[]
    for v in s.vals do
      checkWrite v.region v.ro {} "an arena"
      match v.region with
      | .frame n k => out := out.push (.arena n k)
      | r => fail s!"an arena ({r}) that is not a local instance"
    return out
  /-- The embedded instances of type `et` in parts of these regions, with
  their capabilities. -/
  instances (et : TypeId) (regs : Array (Region × Bool)) : ASet :=
    regs.foldl (fun acc (reg, ro) => acc.insert { ty := et, region := reg, ro }) {}
  embedType (owner : TypeId) (off : Nat) : AM TypeId := do
    for e in ((← types).get owner).elts do
      if let .embed t _ := e.kind then
        if e.off == off then return t
    fail "invalid embedded element"
  fieldsType (owner : TypeId) (arr : Nat) : AM TypeId := do
    for e in ((← types).get owner).elts do
      match e.kind with
      | .fields _ t | .embeds _ t => if e.off == arr then return t
      | _ => pure ()
    fail "invalid array element"
  /-- A view in region `dreg` may designate storage of region `reg` only if
  the storage outlives the view. -/
  checkStorage (reg dreg : Region) : AM Unit := do
    unless ← outlivesM reg dreg do
      fail s!"an array view ({dreg}) may outlive the storage it views ({reg})"

/-- Resolves a call by name for every combination of argument types, and
narrows the stack for each target. -/
def resolveCall (name : String) (st : AStack) : AM (Array (FnId × AStack)) := do
  liftE (resolveCallIn (← get).m name st)

/-- Processes one opcode of one node. -/
def visit (n pc : Nat) : AM Unit := do
  let x ← node n
  let some st := x.states[pc]?.getD none | return
  let some op := x.code.ops[pc]? | fail "opcode index out of range"
  let next (stack : AStack) : AM Unit := propagate n (pc + 1) { st with stack }
  let ne := x.code.embedTypes.size
  match op with
  | .const v =>
    let av ← match v with
      | .ref a ro => do
        let av ← absValue (.ref a ro)
        let m := (← get).m
        -- Literal byte strings are views of static storage.
        if let .array t _ := ← liftE (m.heap.get a) then
          joinCell (.view t .static) (.single { ty := t, region := .static })
        pure av
      | v => absValue v
    next (.single av :: st.stack)
  | .getLocal i =>
    if st.uninit[i]?.getD true then
      fail s!"local variable {i} may be read before it is written"
    next (st.locals[i]! :: st.stack)
  | .putLocal i t => do
    let (v, r) ← pop st.stack
    if t != TypeId.object then
      for a in v.vals do
        unless (← types).isSubtype a.ty t do
          fail s!"a {← tname a.ty} may be written into a local of type {← tname t}"
    propagate n (pc + 1) { stack := r, locals := st.locals.set! i v, uninit := st.uninit.set! i false }
  | .getLocalIdx a => do
    let (_, r) ← pop st.stack
    let la := x.code.arrays[a]!
    let v ← readCell (.elems la.elem (.frame n (ne + a))) (n, pc)
    unless v.isEmpty do next (v :: r)
  | .putLocalIdx a t => do
    let (_, r) ← pop st.stack; let (v, r) ← pop r
    if t != TypeId.object then
      for av in v.vals do
        unless (← types).isSubtype av.ty t do
          fail s!"a {← tname av.ty} may be written into a local array of type {← tname t}"
    let reg := Region.frame n (ne + a)
    checkWrite reg false v "a local array"
    joinCell (.elems x.code.arrays[a]!.elem reg) v
    next r
  | .refLocal i => next (.single { ty := x.code.embedTypes[i]!, region := .frame n i } :: st.stack)
  | .refLocalIdx a => do
    let (_, r) ← pop st.stack
    next (.single { ty := x.code.arrays[a]!.elem, region := .frame n (ne + a) } :: r)
  | .viewLocal a aty => do
    let (d, r) ← pop st.stack
    let reg := Region.frame n (ne + a)
    for (dreg, dro) in ← parts d aty do
      checkWrite dreg dro {} s!"an array view of {← tname aty}"
      unless ← outlivesM reg dreg do
        fail s!"an array view ({dreg}) may outlive the local array it views"
      joinCell (.view aty dreg) (.single { ty := aty, region := reg })
    next r
  | .jump t => propagate n t st
  | .jumpIf t | .jumpIfNot t => do
    let (c, r) ← pop st.stack
    expectOnly c TypeId.bool
    next r
    propagate n t { st with stack := r }
  | .ret => do
    for s in st.stack do
      for v in s.vals do
        if let some m := v.region.owner? then
          if ← isAncestor n m then
            fail s!"a reference to a local instance of {x.code.name}, or to what its arenas \
              hold, may be returned from it"
    let ret ← match x.ret with
      | none => pure st.stack
      | some old => do
        unless old.length == st.stack.length do
          fail s!"{x.code.name} returns stacks of different depths"
        (old.zip st.stack).mapM fun (a, b) => join a b
    if x.ret != some ret then
      setNode n { x with ret := some ret }
      if let some (c, cpc) := x.site then enqueue c cpc
  | .prim p => do
    if let some r ← prim n pc st.stack p then next r
  | .call name => callTargets (← resolveCall name st.stack)
  | .callFn f => callTargets #[(f, st.stack)]
where
  callTargets (targets : Array (FnId × AStack)) : AM Unit := do
    let st := ((← node n).states[pc]?.getD none).get!
    for (f, stack) in targets do
      match (← get).m.fns[f]? with
      | some (.code c) =>
        let k ← child n pc f c
        propagate k 0 (entryState c stack)
        if let some r := (← node k).ret then
          propagate n (pc + 1) { st with stack := r }
      | some (.prim _ p) =>
        if let some r ← prim n pc stack p then propagate n (pc + 1) { st with stack := r }
      | none => fail s!"invalid function {f}"

/-- Runs the worklist to its fixed point. -/
def run : AM Unit := do
  for _ in [0:stepLimit] do
    let s ← get
    match s.queue.back? with
    | none => return
    | some (n, pc) =>
      set { s with queue := s.queue.pop, queued := s.queued.erase (n, pc), steps := s.steps + 1 }
      try visit n pc
      catch e =>
        let x ← node n
        let opText := match x.code.ops[pc]? with
          | some op => (repr op).pretty 60
          | none => "?"
        -- The calls that led there, up to the entry point.
        let mut trail := ""
        let mut site := x.site
        for _ in [0:(← get).nodes.size] do
          let some (c, callPc) := site | break
          let y ← node c
          trail := trail ++ s!"\n  called from {y.code.name}, at opcode {callPc}"
          site := y.site
        throw s!"in {x.code.name}, at opcode {pc} ({opText}): {e}{trail}"
  fail "the analysis did not converge"

end AM

/-! ## The law of exclusivity

`docs/design.md`, section 4.4: at every call of a function, a *place* (a
frame object, or an object embedded in one) that the callee may write must
be reachable from at most one of the stack slots the callee consumes, so
that the callee never writes a place through one argument while holding it
through another. The check runs on the analysis's fixed point:

* the **write set** of a node: the places it or its descendants may write,
  read off the final states (the object or view a write accessor is applied
  to, the storage of the views an element write goes through);
* the **consumed depth** of a node: how deep below its entry stack it
  reaches, from the stack effects of its opcodes and of its children;
* **reachability** of places from a slot: the regions of the slot's values,
  then those found in the abstract heap cells of the places reached, to a
  fixed point.

Primitive accessors are single, atomic accesses and are not checked (storing
a reference to an object into one of its own fields is fine): exclusivity is
about accesses that last as long as a call. Heap, static and arena objects
are not places, though places may be reached through arena objects;
allocating in an arena is not a write of it.
-/

/-- How many stack slots a primitive takes or reads. -/
def Prim.consumes (st : AStack) : Prim → Nat
  | .dup | .drop | .bnot | .intUn _ | .wordUn .. | .wordCount .. | .conv .. | .new
  | .toString | .typeOf | .fieldGet .. | .fieldClear .. | .fieldTest .. | .embedRef ..
  | .arrIsInit _ | .arrLength _ | .fail | .print | .println | .writeByte | .readonly
  | .freeze | .arenaType => 1
  | .swap | .over | .eq | .ne | .band | .bor | .bxor | .beqv | .intBin _ | .intCmp _
  | .intShift _ | .intDivMod | .wordBin .. | .wordCmp .. | .wordShift .. | .wordDivMod _
  | .arrCopy _ | .mulX _ | .mulHL _ | .isSubtype | .fieldPut .. | .fieldsGet .. | .fieldsClear .. | .copy _
  | .fieldsTest .. | .embedsRef .. | .arrayView .. | .arrMake _ | .arrGet _ | .arrRef _
  | .arrClear _ | .arrIsEltInit _ | .strConcat => 2
  | .newIn => 2
  | .rot | .nrot | .fieldsPut .. | .arrPut _ | .arrMakeIn _ => 3
  | .arrSub _ => 4
  | .callExtern _ arity => arity
  | .pick | .roll =>
    match st.head?.map (·.vals.toList) with
    | some [v] => match v.lit with
      | some k => k.toNat + 2
      | none => st.length
    | _ => st.length
  | _ => 0

/-- The frame places a set of values refers to directly. -/
def places (s : ASet) : List Region :=
  s.vals.toList.filterMap fun v => match v.region with
    | .frame .. => some v.region
    | _ => none

/-- The regions of a set that die with a call: places, and what arenas
hold. The law does not protect arena objects, which share one abstract
region per arena (and an arena never frees, so a stale view of its storage
is still memory), but places may be reached through them. -/
def framed (s : ASet) : List Region :=
  s.vals.toList.filterMap fun v => if v.region.owner?.isSome then some v.region else none

/-- Regions reached from others through the abstract heap. -/
def edges (cells : Std.HashMap Key ASet) : Std.HashMap Region (List Region) :=
  cells.fold (init := {}) fun acc k v =>
    let src := match k with
      | .field _ r _ | .elems _ r | .view _ r => r
    if src.owner?.isSome then acc.insert src (acc.getD src [] ++ framed v) else acc

/-- The places (and arena regions) reachable from a set of values. -/
def reach (es : Std.HashMap Region (List Region)) (s : ASet) : List Region := Id.run do
  let mut seen : List Region := []
  let mut todo := framed s
  for _ in [0:es.size + todo.length + 1] do
    match todo with
    | [] => break
    | r :: rest =>
      todo := rest
      unless seen.contains r do
        seen := r :: seen
        todo := es.getD r [] ++ todo
  return seen

/-- The places a primitive writes, given the stack it runs on. -/
def primWrites (s : AState) (stack : AStack) : Prim → List Region
  | p =>
    let slotAt (i : Nat) : List Region := (stack[i]?.map places).getD []
    let through (t : TypeId) : List Region :=
      (stack[0]?.getD ASet.empty).vals.toList.flatMap fun (v : AVal) =>
        places (s.cells.getD (.view t v.region) ASet.empty)
    match p with
    | .fieldPut .. | .fieldClear .. | .fieldsPut .. | .fieldsClear .. | .arrMake _ | .arrSub _
    | .copy _ => slotAt 0
    | .arrayView .. | .arrMakeIn _ => slotAt 1
    | .arrPut t | .arrClear t | .arrCopy t => through t
    -- A C function may write whatever it is given.
    | .callExtern _ arity => (List.range arity).flatMap slotAt
    | _ => []

/-- The primitives a call opcode may run, each with the stack it gets. -/
def primTargets (s : AState) (op : Op) (stack : AStack) : List (Prim × AStack) :=
  let targets : Array (FnId × AStack) := match op with
    | .call name => match resolveCallIn s.m name stack with
      | .ok ts => ts
      | .error _ => #[]
    | .callFn f => #[(f, stack)]
    | _ => #[]
  targets.toList.filterMap fun (f, st) => match s.m.fns[f]? with
    | some (.prim _ p) => some (p, st)
    | _ => none

/-- The places an opcode writes, given its state. -/
def writes (s : AState) (st : State) (n : NodeId) (code : Code) (op : Op) : List Region :=
  match op with
  | .prim p => primWrites s st.stack p
  | .call _ | .callFn _ => (primTargets s op st.stack).flatMap fun (p, stack) => primWrites s stack p
  | .viewLocal _ _ => (st.stack[0]?.map places).getD []
  | .putLocalIdx a _ => [.frame n (code.embedTypes.size + a)]
  | _ => []

def checkExclusivity (s : AState) : Except String Unit := do
  let es := edges s.cells
  let ns := s.nodes
  -- Write sets and consumed depths, children (which have larger indices) first.
  let mut wr : Array (List Region) := Array.replicate ns.size []
  let mut cons : Array Nat := Array.replicate ns.size 0
  for i in (List.range ns.size).reverse do
    let x := ns[i]!
    let entry := (x.states[0]?.getD none).map (·.stack.length) |>.getD 0
    let mut w : List Region := []
    let mut low := entry
    for pc in [0:x.code.ops.size] do
      let some st := x.states[pc]?.getD none | continue
      let op := x.code.ops[pc]!
      w := writes s st i x.code op ++ w
      let used := match op with
        | .prim p => Prim.consumes st.stack p
        | .putLocal .. | .getLocalIdx _ | .refLocalIdx _ | .viewLocal .. | .jumpIf _
        | .jumpIfNot _ => 1
        | .putLocalIdx .. => 2
        | .call _ | .callFn _ =>
          let codeUse := (x.children.filter (·.1.1 == pc)).foldl
            (fun acc (_, k) => Nat.max acc cons[k]!) 0
          (primTargets s op st.stack).foldl (fun acc (p, stack) =>
            Nat.max acc (Prim.consumes stack p)) codeUse
        | _ => 0
      low := Nat.min low (st.stack.length - Nat.min used st.stack.length)
    for (_, k) in x.children do w := wr[k]! ++ w
    wr := wr.set! i w.eraseDups
    cons := cons.set! i (entry - low)
  -- At each call, each written place of a caller is reached from one slot.
  for i in [0:ns.size] do
    let x := ns[i]!
    for ((_, f), k) in x.children do
      let y := ns[k]!
      let some st := y.states[0]?.getD none | continue
      let slots := st.stack.take cons[k]!
      let reached := slots.map (reach es)
      for p in wr[k]! do
        let owner := match p with | .frame m _ => m | _ => k
        -- Only places of the callers: the callee's own frame is fresh.
        if owner < k && (reached.filter (·.contains p)).length ≥ 2 then
          let fname := match s.m.fns[f]? with | some fn => fn.name | none => "?"
          throw s!"exclusivity: {fname}, called from {x.code.name}, writes the local instance {p}, \
            which it may reach through two of its arguments"

/-! ## Freezing

`docs/design.md`, section 4.4: `freeze` makes a read-only reference, and
the analysis proves that it is the only way left to write what it reaches,
so that the object is immutable from then on, at no cost at run time. At
each `freeze`, on the analysis's fixed point:

* what it **freezes** is every region reachable from the slot it takes,
  through references of any capability (an object that a frozen one
  refers to read-only must not change either), static data apart;
* what stays **writable** is every region reachable through read-write
  references from everything else live: the rest of the stack (callers'
  slots included, since a node's stack is the whole stack), and the locals
  and local instances that this node, and each caller at its call, may
  still use (`liveness`);

and the two must not meet. A reference made later can only be copied from
one of those, and what is read through the frozen one is read-only. Heap
objects are told apart by allocation site, so a buffer another live list
reaches through a read-write reference cannot be frozen, even if it is not
the same buffer; nor can a local instance used after the freeze.
-/

/-- The locals, and the local instances and arrays (numbered as their
regions are: instances, then arrays), that a function may use from each of
its opcodes on, the opcode included; one more entry, past the end, for
nothing. -/
structure Liveness where
  locals : Array (Array Bool)
  slots : Array (Array Bool)
  deriving Inhabited

/-- Liveness by backward data flow, to a fixed point: each round only adds,
so there are at most as many rounds as bits. -/
def liveness (c : Code) : Liveness := Id.run do
  let n := c.ops.size
  let nl := c.localTypes.size
  let ne := c.embedTypes.size
  let ns := ne + c.arrays.size
  let mut lo : Array (Array Bool) := Array.replicate (n + 1) (Array.replicate nl false)
  let mut sl : Array (Array Bool) := Array.replicate (n + 1) (Array.replicate ns false)
  let union (a b : Array Bool) : Array Bool := (a.zip b).map fun (x, y) => x || y
  for _ in [0:(nl + ns) * n + 2] do
    let mut changed := false
    for k in [0:n] do
      let pc := n - 1 - k
      let op := c.ops[pc]!
      let succs : List Nat := match op with
        | .ret => []
        | .jump t => [t]
        | .jumpIf t | .jumpIfNot t => [pc + 1, t]
        | _ => [pc + 1]
      let mut l := Array.replicate nl false
      let mut sv := Array.replicate ns false
      for q in succs do
        l := union l (lo[q]?.getD l)
        sv := union sv (sl[q]?.getD sv)
      match op with
      | .getLocal i => l := l.set! i true
      | .putLocal i _ => l := l.set! i false
      | .refLocal i => sv := sv.set! i true
      | .getLocalIdx a | .putLocalIdx a _ | .refLocalIdx a | .viewLocal a _ =>
        sv := sv.set! (ne + a) true
      | _ => pure ()
      if l != lo[pc]! || sv != sl[pc]! then
        lo := lo.set! pc l
        sl := sl.set! pc sv
        changed := true
    if !changed then break
  return { locals := lo, slots := sl }

/-- The values each region's cells may hold. -/
def contents (cells : Std.HashMap Key ASet) : Std.HashMap Region (List AVal) :=
  cells.fold (init := {}) fun acc k v =>
    let src := match k with
      | .field _ r _ | .elems _ r | .view _ r => r
    acc.insert src (acc.getD src [] ++ v.vals.toList)

/-- The regions reachable from some values, static data apart: through
every reference, or through read-write ones only. -/
def reachable (cs : Std.HashMap Region (List AVal)) (start : List AVal) (rwOnly : Bool) :
    List Region := Id.run do
  let mut seen : List Region := []
  let mut todo := start
  let bound := cs.fold (fun n _ vs => n + vs.length) 0 + start.length + 1
  for _ in [0:bound] do
    match todo with
    | [] => break
    | v :: rest =>
      todo := rest
      if v.region == .value || v.region == .static || (rwOnly && v.ro) then continue
      unless seen.contains v.region do
        seen := v.region :: seen
        todo := cs.getD v.region [] ++ todo
  return seen

def checkFreeze (s : AState) : Except String Unit := do
  let cs := contents s.cells
  let mut lives : Std.HashMap FnId Liveness := {}
  for n in [0:s.nodes.size] do
    let x := s.nodes[n]!
    for pc in [0:x.code.ops.size] do
      let some st := x.states[pc]?.getD none | continue
      let op := x.code.ops[pc]!
      -- Only `std::freeze` may resolve to it: names are qualified.
      let freezes := match op with
        | .prim .freeze => true
        | .call "std::freeze" | .callFn _ =>
          (primTargets s op st.stack).any fun (p, _) => (p matches .freeze)
        | _ => false
      let some slot := st.stack.head? | continue
      unless freezes do continue
      let frozen := reachable cs slot.vals.toList false
      if frozen.isEmpty then continue
      let clash (vs : List AVal) : Option Region :=
        (reachable cs vs true).find? frozen.contains
      let fail (r : Region) (through : String) : Except String Unit :=
        throw s!"freeze in {x.code.name}, at opcode {pc}: what it freezes ({r}) may still be \
          written through {through}"
      if let some r := clash ((st.stack.drop 1).flatMap (·.vals.toList)) then
        fail r "another value on the stack"
      -- This node after the freeze, then each caller after its call.
      let mut cur := n
      let mut here := pc
      let mut locals := st.locals
      for _ in [0:s.nodes.size] do
        let y := s.nodes[cur]!
        let lv ← match lives[y.fn]? with
          | some lv => pure lv
          | none => do
            let lv := liveness y.code
            lives := lives.insert y.fn lv
            pure lv
        let lo := lv.locals[here + 1]?.getD #[]
        for i in [0:locals.size] do
          if lo[i]?.getD false then
            if let some r := clash locals[i]!.vals.toList then
              fail r s!"a local variable of {y.code.name}"
        let sl := lv.slots[here + 1]?.getD #[]
        for k in [0:sl.size] do
          if sl[k]! then
            if let some r := clash [{ ty := TypeId.object, region := .frame cur k }] then
              fail r s!"a local instance of {y.code.name}"
        match y.site with
        | some (p, cpc) =>
          cur := p
          here := cpc
          locals := ((s.nodes[p]!.states[cpc]?.getD none).map (·.locals)).getD #[]
        | none => break

/-- Closes every type that is defined but still open, as compiling does,
registering their accessors. -/
def closeAll (m : Machine) : Except String Machine := do
  let mut m := m
  for t in [0:m.types.infos.size] do
    if (m.types.get t).state == .open then
      m := (← (M.closeType t).run m).2
  return m

/-- What the analysis found. -/
structure Result where
  /-- The machine the program was analysed in, with every type closed. -/
  m : Machine
  nodes : Array Node
  steps : Nat
  /-- The functions in the call tree. -/
  functions : Array String

/-- Analyses the program from an entry point, a function registered without
parameters. -/
def analyze (m : Machine) (entry : String) : Except String Result := do
  let m ← closeAll m
  let some f := m.registry.noArgs? entry | throw s!"no entry point {entry}"
  let some (.code c) := m.fns[f]? | throw s!"entry point {entry} is not compiled code"
  let root : Node := { fn := f, code := c, parent := none, site := none,
                       states := Array.replicate c.ops.size none }
  let go : AM Unit := do
    modify fun s => { s with nodes := #[root] }
    AM.propagate 0 0 (AM.entryState c [])
    AM.run
    match (← AM.node 0).ret with
    | some [] => pure ()
    | some st => AM.fail s!"{entry} leaves {st.length} value(s) on the stack"
    | none => pure ()
  let (_, s) ← StateT.run go ({ m } : AState)
  checkExclusivity s
  checkFreeze s
  let names := s.nodes.map (·.code.name) |>.toList.eraseDups.toArray
  return { m := s.m, nodes := s.nodes, steps := s.steps, functions := names }

end T1k.Analysis
