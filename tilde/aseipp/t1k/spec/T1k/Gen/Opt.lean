-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Std.Data.HashMap
import T1k.Gen.Reg

/-!
# Optimizing register code

Two passes over a function's register code, once `lower` has made it.

`inlineCalls` replaces the calls of small functions with their code. A
callee's window starts at its first argument's slot, so its code runs in
the caller's window as it is, every slot moved up by where the call's
arguments start: the arguments are already where it reads its parameters,
and it leaves its results where the caller looks for them. Its returns
jump to the end of its code, and its labels are renumbered past the
caller's. Calls are a fifth of what a program like `t1kc` runs, most of
them of functions of a few instructions (an accessor, a test), whose call
and return cost more than their work. The program's call graph is acyclic
(the analysis refuses recursion), and callees are compiled before their
callers, so a callee's code has its own calls inlined already, and
inlining ends.

`optimize` then cleans up what inlining and lowering leave:

* moves coalesce: a value computed into one slot only to be moved to
  another is computed there, so that an inlined callee leaves its
  result where its caller wants it;
* copy propagation: an instruction reads the slot a move copied from
  rather than the copy, so that the moves into a call's argument slots,
  once the call is inlined, have no more readers; and an instruction that
  computes what a slot already holds (the same constant, the same
  address of a part, the same sum of the same slots) copies it instead;
* moves and constants nothing reads are removed, and so are instructions
  with no other effect than their result;
* an instruction whose result a move copies right away, its slot read by
  nothing else, writes the move's destination instead;
* a comparison whose result only a branch reads becomes a
  compare-and-branch;
* jumps to jumps go to the last one, jumps to the next instruction go,
  and code nothing reaches goes.
-/

namespace T1k.Gen

namespace RO

/-- Whether it writes two word slots: the one its first operand names, and
the next. -/
def writesTwo (o : RO) : Bool := o == .idivmod || o == .wdivmod || o == .mulhl

/-- Whether its only effect is its result, which may go if nothing reads
it: it cannot fail, and reads nothing but its operands' slots. -/
def pure : RO → Bool
  | .movr | .movw | .kr | .kw | .kw32 | .kw64 | .lref | .eref | .erefl
  | .eqr | .eqw | .eqwi | .bnot | .bbin _ | .icmp _ | .icmpi _ | .wcmp _ _ | .wun _ _ => true
  -- Division and remainder fail on zero.
  | .wbin _ op => op != 3 && op != 4
  | .idivp | .imodp => true
  | _ => false

/-- Whether its result depends on its operands' slots alone, never on
memory, so that the same instruction on the same slots computes the same
value: one that fails does so the first time. -/
def reusable : RO → Bool
  | .kr | .kw | .kw32 | .kw64 | .lref | .eref | .erefl | .typeof
  | .ibin _ | .ibini _ | .iun _ | .icmp _ | .icmpi _ | .ishift _ | .idivp | .imodp
  | .wbin _ _ | .wun _ _ | .wcmp _ _ | .wshift _ _ | .wcount | .mulx | .conv
  | .eqr | .eqw | .eqwi | .bnot | .bbin _ => true
  | _ => false

/-- Whether it reads memory, a part of an object: a field, an element, a
length, whether one is set; what it reads stays while nothing writes. -/
def load : RO → Bool
  | .fget _ | .xget _ | .aget _ | .alen | .ainit | .ftest | .xtest | .atest => true
  | _ => false

/-- Whether it writes no memory a load reads, and calls nothing that may:
anything else (a store, an allocation, a call, output) makes loads read
again. -/
def keepsMemory (o : RO) : Bool :=
  o.reusable || o.load || match o with
    | .movr | .movw | .subtype | .idivmod | .idivp | .imodp | .wdivmod | .mulhl
    | .jmp | .jz | .jnz | .jmpl | .jzl | .jnzl | .jcmp _ | .jcmpi _ | .tcase
    | .ret | .retf | .trap | .fail | .exit => true
    | _ => false

end RO

/-- A slot operand: of the object window (`true`) or the word window. -/
def Fld.slot? : Fld → Option (Bool × Nat)
  | .r n => some (true, n)
  | .w n => some (false, n)
  | _ => none

def Fld.label? : Fld → Option Nat
  | .lab16 l | .lab32 l => some l
  | _ => none

/-- What the code of a function needs to know of the functions it calls
and the externs: the objects and words each takes, and gives back; and the
objects and words the function itself returns. -/
structure Sigs where
  call : Nat → Nat × Nat × Nat × Nat
  ext : Nat → Nat × Nat × Nat × Nat
  rets : Nat × Nat

/-- The slots an instruction reads and writes. A call reads its arguments
and writes its results, and leaves the slots from its window's start on
to its callee (`clobber`, a slot of each class). -/
structure Eff where
  uses : List (Bool × Nat) := []
  defs : List (Bool × Nat) := []
  clobber : Option (Nat × Nat) := none
  deriving Inhabited

namespace RInstr

/-- Whether it is an instruction that runs: not a label, note or marker. -/
def runs : RInstr → Bool
  | .i .. | .tcase .. => true
  | _ => false

/-- The positions of the operands it reads, each of which a slot that
holds the same value may stand for. A call's or an extern's slots say
where its window starts: they are not read. -/
def readPos : RInstr → List Nat
  | .i o fs d =>
    if o == .call || o == .callf || o == .extern then [] else
    (List.range fs.length).filter fun k =>
      (fs[k]!.slot?).isSome && d != some k && !(o.writesTwo && k == 0)
  | _ => []

private def callEff (s : Nat × Nat × Nat × Nat) (br bw : Nat) : Eff :=
  let (npr, npw, nrr, nrw) := s
  { uses := (List.range npr).map (fun i => (true, br + i)) ++
      (List.range npw).map (fun i => (false, bw + i)),
    defs := (List.range nrr).map (fun i => (true, br + i)) ++
      (List.range nrw).map (fun i => (false, bw + i)),
    clobber := some (br, bw) }

def eff (sg : Sigs) (ri : RInstr) : Eff :=
  match ri with
  | .i o fs d =>
    match o, fs with
    | .call, [.r br, .w bw, _, .fnAt g] | .callf, [.r br, .w bw, _, .fnAt g] =>
      callEff (sg.call g) br bw
    | .extern, [.r br, .w bw, .u32 e] => callEff (sg.ext e) br bw
    | .ret, _ | .retf, _ =>
      let (rr, rw) := sg.rets
      { uses := (List.range rr).map ((true, ·)) ++ (List.range rw).map ((false, ·)) }
    | _, _ =>
      let uses := (readPos ri).filterMap fun k => fs[k]!.slot?
      let defs := if o.writesTwo then
          match fs with
          | .w n :: _ => [(false, n), (false, n + 1)]
          | _ => []
        else match d with
          | some k => (fs[k]?.bind Fld.slot?).toList
          | none => []
      { uses, defs }
  | .tcase slot _ => { uses := [(true, slot)] }
  | _ => {}

/-- Where control may go after it: the labels it jumps to, and whether it
may go on to the next instruction. -/
def flow : RInstr → List Nat × Bool
  | .i o fs _ =>
    let labs := fs.filterMap Fld.label?
    match o with
    | .jmp | .jmpl => (labs, false)
    | .ret | .retf | .fail | .trap | .exit => ([], false)
    | _ => (labs, true)
  | .tcase _ cs => (cs.map (·.2), false)
  | _ => ([], true)

/-- The labels it jumps to, renamed. -/
def mapTargets (f : Nat → Nat) : RInstr → RInstr
  | .i o fs d => .i o (fs.map fun
      | .lab16 l => .lab16 (f l)
      | .lab32 l => .lab32 (f l)
      | x => x) d
  | .tcase s cs => .tcase s (cs.map fun (t, l) => (t, f l))
  | ri => ri

/-- Its labels renamed, those it defines and those it jumps to. -/
def mapLabels (f : Nat → Nat) : RInstr → RInstr
  | .label l => .label (f l)
  | ri => ri.mapTargets f

/-- Its slots moved up: objects by `br`, words by `bw`. -/
def shiftSlots (br bw : Nat) : RInstr → RInstr
  | .i o fs d => .i o (fs.map fun
      | .r n => .r (n + br)
      | .w n => .w (n + bw)
      | x => x) d
  | .tcase s cs => .tcase (s + br) cs
  | ri => ri

end RInstr

/-- The largest label code defines or names. -/
def maxLabel (code : Array RInstr) : Nat :=
  code.foldl (init := 0) fun m ri => match ri with
    | .label l => Nat.max m l
    | .i _ fs _ => fs.foldl (fun m f => (f.label?.map (Nat.max m)).getD m) m
    | .tcase _ cs => cs.foldl (fun m (_, l) => Nat.max m l) m
    | _ => m

/-- The instructions that run, but for returns: what inlining a function
adds to its caller. -/
def inlineSize (code : Array RInstr) : Nat :=
  code.foldl (init := 0) fun n ri => match ri with
    | .i .ret _ _ => n
    | ri => if ri.runs then n + 1 else n

/-- The most instructions (`inlineSize`) a function may have for its calls
to be inlined: about what a call and a return cost. -/
def inlineLimit : Nat := 16

/-- What inlining needs of a callee: its code and the slots its windows
need. -/
structure Inlinee where
  code : Array RInstr
  nr : Nat
  nw : Nat

/-- Replaces the calls of the functions `callee` gives (those without a
frame of bytes) with their code, between markers that say whose it is;
the windows grow to hold the callees'. -/
def inlineCalls (callee : Nat → Option Inlinee) (code : Array RInstr) (nr nw : Nat) :
    Array RInstr × Nat × Nat := Id.run do
  let mut next := maxLabel code + 1
  let mut out : Array RInstr := #[]
  let mut nr := nr
  let mut nw := nw
  for ri in code do
    if let .i .call [.r br, .w bw, .u8 0, .fnAt g] _ := ri then
      if let some c := callee g then
        if br + c.nr ≤ 256 && bw + c.nw ≤ 256 then
          let base := next
          let done := base + maxLabel c.code + 1
          next := done + 1
          -- A return falls into the caller's code if it is the callee's
          -- last instruction, and jumps there otherwise.
          let last := ((List.range c.code.size).filter (c.code[·]!.runs)).getLast?
          out := out.push (.inl g)
          for j in [0:c.code.size] do
            match c.code[j]! with
            | .i .ret _ _ => unless last == some j do out := out.push (.i .jmp [.lab16 done])
            | x => out := out.push ((x.shiftSlots br bw).mapLabels (· + base))
          out := out.push .inlEnd
          out := out.push (.label done)
          nr := Nat.max nr (br + c.nr)
          nw := Nat.max nw (bw + c.nw)
          continue
    out := out.push ri
  return (out, nr, nw)

/-! ## The flow of control -/

/-- The successors of each instruction, by index. -/
def successors (code : Array RInstr) : Array (List Nat) := Id.run do
  let mut at_ : Std.HashMap Nat Nat := {}
  for i in [0:code.size] do
    if let .label l := code[i]! then at_ := at_.insert l i
  let n := code.size
  return (List.range n).toArray.map fun i =>
    let (labs, on) := code[i]!.flow
    labs.filterMap (at_[·]?) ++ (if on && i + 1 < n then [i + 1] else [])

/-! ## Copy propagation -/

/-- What an instruction computes, for `RO.reusable` ones: its opcode and
its operands but its destination. -/
abbrev Expr := RO × List Fld

/-- What holds before an instruction: for each slot, the slot a move
copied it from, if neither has been written since; and the expression it
holds, if no slot the expression reads has been written since. -/
structure Copies where
  r : Array (Option Nat)
  w : Array (Option Nat)
  er : Array (Option Expr)
  ew : Array (Option Expr)
  deriving BEq, Inhabited

/-- The slots an expression reads. -/
def Expr.reads (e : Expr) : List (Bool × Nat) := e.2.filterMap Fld.slot?

/-- An instruction's expression, if `RO.reusable` or a load, with its
destination. -/
def RInstr.expr? : RInstr → Option ((Bool × Nat) × Expr)
  | .i o fs (some k) =>
    if !(o.reusable || o.load) then none else
    match fs[k]?.bind Fld.slot? with
    | some d => some (d, (o, fs.eraseIdx k))
    | none => none
  | _ => none

namespace Copies

def get (c : Copies) (isR : Bool) (n : Nat) : Option Nat :=
  ((if isR then c.r else c.w)[n]?).join

def empty (nr nw : Nat) : Copies :=
  { r := Array.replicate nr none, w := Array.replicate nw none,
    er := Array.replicate nr none, ew := Array.replicate nw none }

def expr (c : Copies) (isR : Bool) (n : Nat) : Option Expr :=
  ((if isR then c.er else c.ew)[n]?).join

private def update (c : Copies) (isR : Bool) (f : Array (Option Nat) → Array (Option Nat)) : Copies :=
  if isR then { c with r := f c.r } else { c with w := f c.w }

private def updateE (c : Copies) (isR : Bool) (f : Array (Option Expr) → Array (Option Expr)) : Copies :=
  if isR then { c with er := f c.er } else { c with ew := f c.ew }

/-- A slot written: its copy, the copies of it, its expression and the
expressions that read it no longer hold. -/
def kill (c : Copies) (isR : Bool) (n : Nat) : Copies :=
  let c := c.update isR fun a => (a.setIfInBounds n none).map fun s => if s == some n then none else s
  let gone (e : Option Expr) : Option Expr :=
    match e with
    | some x => if x.reads.contains (isR, n) then none else e
    | none => none
  { c with er := c.er.map gone, ew := c.ew.map gone } |>.updateE isR (·.setIfInBounds n none)

/-- A call: the slots from its window's start on are the callee's. -/
def killFrom (c : Copies) (br bw : Nat) : Copies :=
  let f (b : Nat) (a : Array (Option Nat)) : Array (Option Nat) :=
    (List.range a.size).toArray.map fun d => match a[d]! with
      | some s => if d ≥ b || s ≥ b then none else some s
      | none => none
  let past (s : Bool × Nat) : Bool := if s.1 then s.2 ≥ br else s.2 ≥ bw
  let g (b : Nat) (a : Array (Option Expr)) : Array (Option Expr) :=
    (List.range a.size).toArray.map fun d => match a[d]! with
      | some e => if d ≥ b || e.reads.any past then none else some e
      | none => none
  { r := f br c.r, w := f bw c.w, er := g br c.er, ew := g bw c.ew }

def meet (a b : Copies) : Copies :=
  let f {α : Type} [BEq α] (x y : Array (Option α)) : Array (Option α) :=
    (List.range (Nat.min x.size y.size)).toArray.map fun i => if x[i]! == y[i]! then x[i]! else none
  { r := f a.r b.r, w := f a.w b.w, er := f a.er b.er, ew := f a.ew b.ew }

/-- Memory written: what loads read no longer holds. -/
def forgetLoads (c : Copies) : Copies :=
  let f (a : Array (Option Expr)) : Array (Option Expr) := a.map fun
    | some (o, args) => if o.load then none else some (o, args)
    | none => none
  { c with er := f c.er, ew := f c.ew }

/-- A slot of a class that holds an expression. -/
def holding (c : Copies) (isR : Bool) (e : Expr) : Option Nat :=
  let a := if isR then c.er else c.ew
  (List.range a.size).find? fun d => a[d]! == some e

/-- The copies after an instruction. A move records the slot it read, not
what that slot is a copy of, so that a copy depends on its move alone and
the dataflow only ever loses copies; rounds of `optimize` follow chains. -/
def step (sg : Sigs) (c : Copies) (ri : RInstr) : Copies :=
  let move (isR : Bool) (d s : Nat) : Copies :=
    if s == d then c else
    -- What s holds, unless it reads the slot the move writes.
    let e := (c.expr isR s).filter fun x => !x.reads.contains (isR, d)
    ((c.kill isR d).update isR (·.setIfInBounds d (some s))).updateE isR (·.setIfInBounds d e)
  match ri with
  | .i .movr [.r d, .r s] _ => move true d s
  | .i .movw [.w d, .w s] _ => move false d s
  | _ =>
    let e := ri.eff sg
    let c := match e.clobber with
      | some (br, bw) => c.killFrom br bw
      | none => c
    let c := e.defs.foldl (fun c (isR, n) => c.kill isR n) c
    let c := match ri with
      | .i o _ _ => if o.keepsMemory then c else c.forgetLoads
      | _ => c
    match ri.expr? with
    | some ((isR, d), x) =>
      if x.reads.contains (isR, d) then c else c.updateE isR (·.setIfInBounds d (some x))
    | none => c

end Copies

/-- The copies that hold before each instruction (`none` where nothing
reaches, or where the dataflow did not settle, which it always does): a
forward dataflow, meeting by intersection. -/
def copyFacts (sg : Sigs) (code : Array RInstr) (succs : Array (List Nat)) (nr nw : Nat) :
    Array (Option Copies) := Id.run do
  let n := code.size
  let mut inn : Array (Option Copies) := Array.replicate n none
  if n == 0 then return inn
  inn := inn.set! 0 (some (Copies.empty nr nw))
  let mut work : List Nat := [0]
  -- Each instruction's facts only shrink once set, so each is visited at
  -- most once per fact it loses, and once more.
  for _ in [0:n * (2 * (nr + nw) + 2) + 1] do
    match work with
    | [] => break
    | i :: rest =>
      work := rest
      let some c := inn[i]! | continue
      let out := c.step sg code[i]!
      for t in succs[i]! do
        let merged := match inn[t]! with
          | none => out
          | some old => old.meet out
        if inn[t]! != some merged then
          inn := inn.set! t (some merged)
          work := t :: work
  return if work.isEmpty then inn else Array.replicate n none

/-- An instruction reading, for each slot it reads, the slot it is a copy
of. -/
def rewriteOperands (c : Copies) (ri : RInstr) : RInstr :=
  match ri with
  | .i o fs d =>
    let pos := ri.readPos
    .i o ((List.range fs.length).map fun k =>
      let f := fs[k]!
      if pos.contains k then match f with
        | .r n => .r ((c.get true n).getD n)
        | .w n => .w ((c.get false n).getD n)
        | f => f
      else f) d
  | .tcase s cs => .tcase ((c.get true s).getD s) cs
  | ri => ri

/-- The constant a word slot holds, if a constant's instruction wrote it. -/
def Copies.const (c : Copies) : Fld → Option Int
  | .w n => match c.expr false n with
    | some (.kw, [.s16 v]) => some v
    | some (.kw32, [.s32 v]) => some v
    | some (.kw64, [.u32 lo, .u32 hi]) => some (signedBits 64 ((hi * 2 ^ 32 + lo : Nat) : Int))
    | _ => none
  | _ => none

/-- `k` where `v` is 2^k. -/
def log2Exact (v : Int) : Option Nat :=
  if v < 1 then none else
  let k := Nat.log2 v.toNat
  if 2 ^ k == v.toNat then some k else none

/-- An instruction that reads a constant in a slot, in its form with the
constant as an immediate, where it has one: arithmetic on `std::int` and
its comparisons with a signed byte (either operand, where the order does
not matter or can be turned round), division and remainder by a power of
two as shifts and masks (`IDIVP`, `IMODP`), a compare-and-branch with 16
bits. The slot's constant was written sign-extended from at most as many
bits, so the immediate is the same 64 bits. -/
def foldImm (c : Copies) (ri : RInstr) : RInstr :=
  match ri with
  | .i (.ibin k) [d, a, b] dst =>
    -- add, mul, and, or, xor, eqv, min, max
    let commutes := k == 0 || k == 2 || (5 ≤ k && k ≤ 10)
    match c.const b, c.const a with
    | some v, _ =>
      match (if k == 3 || k == 4 then log2Exact v else none) with
      | some e => .i (if k == 3 then .idivp else .imodp) [d, a, .u8 e] dst
      | none => if Fld.fits 8 v then .i (.ibini k) [d, a, .s8 v] dst else ri
    | none, some v => if commutes && Fld.fits 8 v then .i (.ibini k) [d, b, .s8 v] dst else ri
    | none, none => ri
  | .i (.icmp op) [d, a, b] dst =>
    -- < <= > >=, and the other way round
    let swapped := match op with
      | 0 => 2 | 1 => 3 | 2 => 0 | _ => 1
    match c.const b, c.const a with
    | some v, _ => if Fld.fits 8 v then .i (.icmpi op) [d, a, .s8 v] dst else ri
    | none, some v => if Fld.fits 8 v then .i (.icmpi swapped) [d, b, .s8 v] dst else ri
    | none, none => ri
  | .i .eqw [d, a, b] dst =>
    match c.const b, c.const a with
    | some v, _ => if Fld.fits 8 v then .i .eqwi [d, a, .s8 v] dst else ri
    | none, some v => if Fld.fits 8 v then .i .eqwi [d, b, .s8 v] dst else ri
    | none, none => ri
  | .i (.jcmp cc) [a, b, l] dst =>
    if !cc.onWords then ri else
    match c.const b, c.const a with
    | some v, _ => if Fld.fits 16 v then .i (.jcmpi cc) [a, .s16 v, l] dst else ri
    | none, some v => if Fld.fits 16 v then .i (.jcmpi cc.swap) [b, .s16 v, l] dst else ri
    | none, none => ri
  | ri => ri

/-- An instruction rewritten by what holds before it: one that computes
what a slot holds is a move from that slot; any other takes its constants
as immediates where it can (`foldImm`), and reads the slots its other
operands are copies of. -/
def rewriteReads (c : Copies) (ri : RInstr) : RInstr :=
  match ri.expr? with
  | some ((isR, d), x) =>
    match c.holding isR x with
    | some h => if isR then .i .movr [.r d, .r h] (some 0) else .i .movw [.w d, .w h] (some 0)
    | none => rewriteOperands c (foldImm c ri)
  | none => rewriteOperands c (foldImm c ri)

/-! ## Liveness -/

private def bit (n : Nat) : Nat := 2 ^ n

private def clear (x n : Nat) : Nat := if x.testBit n then x - bit n else x

/-- The slots some path from each instruction reads before writing, as
bit sets of objects and words: a backward dataflow, by rounds over the
code from its end. Sets only grow, so it settles; were it not to, every
slot would be live. -/
def liveIn (sg : Sigs) (code : Array RInstr) (succs : Array (List Nat)) (nr nw : Nat) :
    Array (Nat × Nat) := Id.run do
  let n := code.size
  let effs := code.map (·.eff sg)
  let mut live : Array (Nat × Nat) := Array.replicate n (0, 0)
  let mut settled := false
  for _ in [0:n * (nr + nw) + 2] do
    let mut changed := false
    for k in [0:n] do
      let i := n - 1 - k
      let (outR, outW) := succs[i]!.foldl (fun (r, w) t => (r ||| live[t]!.1, w ||| live[t]!.2)) (0, 0)
      let e := effs[i]!
      let (r1, w1) := e.defs.foldl (fun (r, w) (isR, s) =>
        if isR then (clear r s, w) else (r, clear w s)) (outR, outW)
      let v := e.uses.foldl (fun (r, w) (isR, s) =>
        if isR then (r ||| bit s, w) else (r, w ||| bit s)) (r1, w1)
      if v != live[i]! then
        live := live.set! i v
        changed := true
    if !changed then
      settled := true
      break
  return if settled then live else Array.replicate n (2 ^ nr - 1, 2 ^ nw - 1)

/-- What is live after an instruction: before any of its successors. -/
def liveOut (live : Array (Nat × Nat)) (succs : Array (List Nat)) (i : Nat) : Nat × Nat :=
  succs[i]!.foldl (fun (r, w) t => (r ||| live[t]!.1, w ||| live[t]!.2)) (0, 0)

def isLive (l : Nat × Nat) : Bool × Nat → Bool
  | (true, n) => l.1.testBit n
  | (false, n) => l.2.testBit n

/-! ## Coalescing -/

/-- The predecessors of each instruction. -/
def predecessors (succs : Array (List Nat)) : Array (List Nat) := Id.run do
  let mut p : Array (List Nat) := Array.replicate succs.size []
  for i in [0:succs.size] do
    for t in succs[i]! do p := p.modify t (i :: ·)
  return p

/-- Its operands naming slot `s` of a class name `d` instead. -/
def RInstr.renameSlot (isR : Bool) (s d : Nat) : RInstr → RInstr
  | .i o fs k => .i o (fs.map fun
      | .r n => .r (if isR && n == s then d else n)
      | .w n => .w (if !isR && n == s then d else n)
      | x => x) k
  | .tcase n cs => .tcase (if isR && n == s then d else n) cs
  | ri => ri

/-- Whether it names a slot in any way: an operand, a slot a call reads,
writes or leaves to its callee. -/
def RInstr.names (sg : Sigs) (ri : RInstr) (slot : Bool × Nat) : Bool :=
  let e := ri.eff sg
  let field := match ri with
    | .i _ fs _ => fs.any (·.slot? == some slot)
    | .tcase n _ => slot == (true, n)
    | _ => false
  field || e.uses.contains slot || e.defs.contains slot ||
    match e.clobber with
    | some (br, bw) => if slot.1 then slot.2 ≥ br else slot.2 ≥ bw
    | none => false

/-- For the move at `m` from slot `s` to slot `d` (of a class), the
instructions that compute the values it may move (each writing `s` alone)
and those between them and the move, if renaming `s` to `d` in all of
them makes the move useless: `s` is read nowhere else, and `d` is named
nowhere in between and read nowhere the values go but through the move.
An instruction that computes one from an older value of `s` brings those
that compute that one in. One that reads `d`, before it writes it, must
come first: nothing in between may lead to it, as `d` holds the values
from then on. -/
def coalescible (sg : Sigs) (code : Array RInstr) (succs preds : Array (List Nat))
    (live : Array (Nat × Nat)) (busy : Array Bool) (m : Nat) (isR : Bool) (d s : Nat) :
    Option (List Nat) := Id.run do
  let sl := (isR, s)
  let dl := (isR, d)
  if isLive (liveOut live succs m) sl then return none
  -- Back from the move to the instructions that write s.
  let mut seen : Array Bool := Array.replicate code.size false
  let mut region : List Nat := []
  let mut work := preds[m]!
  for _ in [0:code.size + succs.foldl (fun k x => k + x.length) 0 + 2] do
    match work with
    | [] => break
    | p :: rest =>
      work := rest
      if seen[p]! then continue
      seen := seen.set! p true
      if busy[p]! || p == m then return none
      let ri := code[p]!
      let e := ri.eff sg
      if e.defs.contains sl then
        -- A writer of s alone, through its one destination.
        match ri with
        | .i o fs (some k) =>
          if o.writesTwo || o == .call || o == .callf || o == .extern || e.defs != [sl] ||
              fs[k]?.bind Fld.slot? != some sl || e.clobber.isSome then return none
        | _ => return none
        -- From an older value of s: what computes that comes in too.
        if e.uses.contains sl then
          if p == 0 then return none
          work := preds[p]! ++ work
      else
        if ri.names sg dl then return none
        -- s is live here: the code's start is not in the way.
        if p == 0 then return none
        work := preds[p]! ++ work
      region := p :: region
  if !work.isEmpty then return none
  if region.isEmpty then return none
  -- No other way out with s or d live.
  for p in region do
    for t in succs[p]! do
      unless t == m || seen[t]! do
        let l := live[t]!
        if isLive l sl || isLive l dl then return none
    -- A writer that reads d comes first.
    if (code[p]!.eff sg).uses.contains dl then
      if preds[p]!.any (seen[·]!) then return none
  return some region

/-- Moves whose source slot can be the destination instead go: the
instructions that compute the value write the destination. -/
def coalesce (sg : Sigs) (code : Array RInstr) (nr nw : Nat) : Array RInstr := Id.run do
  let succs := successors code
  let preds := predecessors succs
  let live := liveIn sg code succs nr nw
  let mut code := code
  let mut busy : Array Bool := Array.replicate code.size false
  for m in [0:code.size] do
    let mv : Option (Bool × Nat × Nat) := match code[m]! with
      | .i .movr [.r d, .r s] _ => if d == s then none else some (true, d, s)
      | .i .movw [.w d, .w s] _ => if d == s then none else some (false, d, s)
      | _ => none
    if let some (isR, d, s) := mv then
      if busy[m]! then continue
      if let some region := coalescible sg code succs preds live busy m isR d s then
        for p in region do
          code := code.set! p (code[p]!.renameSlot isR s d)
          busy := busy.set! p true
        code := code.set! m (code[m]!.renameSlot isR s d)
        busy := busy.set! m true
  return code

/-! ## The passes -/

/-- The code without the instructions `drop` marks, and the notes before
them (a note names what the next instruction reads), and without inlined
code that is left with no instructions. -/
def compact (code : Array RInstr) (drop : Array Bool) : Array RInstr := Id.run do
  let mut out : Array RInstr := #[]
  let mut notes : Array RInstr := #[]
  for i in [0:code.size] do
    match code[i]! with
    | ri@(.note _) => notes := notes.push ri
    | .inlEnd =>
      match out.back? with
      | some (.inl _) => if notes.isEmpty then out := out.pop else out := out.push .inlEnd
      | _ => out := out.push .inlEnd
    | ri =>
      if drop[i]! then
        if ri.runs then notes := #[]
      else
        for x in notes do out := out.push x
        out := out.push ri
        notes := #[]
  for x in notes do out := out.push x
  return out

/-- Copy propagation, then the instructions whose results nothing reads
go. -/
def propagate (sg : Sigs) (code : Array RInstr) (nr nw : Nat) : Array RInstr := Id.run do
  let succs := successors code
  let facts := copyFacts sg code succs nr nw
  let code := (List.range code.size).toArray.map fun i => match facts[i]! with
    | some c => rewriteReads c code[i]!
    | none => code[i]!
  let live := liveIn sg code succs nr nw
  let drop := (List.range code.size).toArray.map fun i => match code[i]! with
    | .i .movr [.r d, .r s] _ => d == s || !isLive (liveOut live succs i) (true, d)
    | .i .movw [.w d, .w s] _ => d == s || !isLive (liveOut live succs i) (false, d)
    | ri@(.i o _ _) =>
      let e := ri.eff sg
      o.pure && !e.defs.isEmpty && !(e.defs.any (isLive (liveOut live succs i)))
    | _ => false
  return compact code drop

/-- An instruction whose result the next one, a move, copies, writes the
move's destination instead, if nothing else reads its slot; a comparison
whose result only the next one, a branch, reads, becomes a
compare-and-branch. -/
def combine (sg : Sigs) (code : Array RInstr) (nr nw : Nat) : Array RInstr := Id.run do
  let succs := successors code
  let live := liveIn sg code succs nr nw
  let mut code := code
  let mut drop := Array.replicate code.size false
  for i in [0:code.size] do
    if i + 1 ≥ code.size || drop[i]! then continue
    let dead (s : Bool × Nat) : Bool := !isLive (liveOut live succs (i + 1)) s
    let ri := code[i]!
    match code[i + 1]! with
    | .i mv [e, src] _ =>
      if mv == .movr || mv == .movw then
        if let .i o fs (some k) := ri then
          if !o.writesTwo && o != .movr && o != .movw then
            if let (some d, some s, some (eR, _)) := (fs[k]?.bind Fld.slot?, src.slot?, e.slot?) then
              if d == s && eR == d.1 && dead d then
                code := code.set! i (.i o (fs.set k e) (some k))
                drop := drop.set! (i + 1) true
      else if mv == .jz || mv == .jnz then
        if let (.w c, .lab16 l, .i o fs _) := (e, src, ri) then
          let sense := mv == .jnz
          let cmp : Option (Cond × Bool) := match o with
            | .icmp op => some (Cond.ofCmp op true, false)
            | .icmpi op => some (Cond.ofCmp op true, true)
            | .wcmp k op => some (Cond.ofCmp op (kindOfCode k).signed, false)
            | .eqw => some (.eq, false)
            | .eqwi => some (.eq, true)
            | .eqr => some (.req, false)
            | _ => none
          match cmp, fs with
          | some (cc, isImm), [.w d, a, b] =>
            if d == c && dead (false, d) then
              let cc := if sense then cc else cc.negate
              let b := match b with
                | .s8 v => .s16 v
                | b => b
              code := code.set! i (.i (if isImm then .jcmpi cc else .jcmp cc) [a, b, .lab32 l])
              drop := drop.set! (i + 1) true
          | _, _ =>
            if let (.bnot, [.w d, .w s]) := (o, fs) then
              if d == c && dead (false, d) then
                code := code.set! i (.i (if sense then .jz else .jnz) [.w s, .lab16 l])
                drop := drop.set! (i + 1) true
    | _ => pure ()
  return compact code drop

/-- Where each label is, by index. -/
def labelIndex (code : Array RInstr) : Std.HashMap Nat Nat := Id.run do
  let mut at_ : Std.HashMap Nat Nat := {}
  for i in [0:code.size] do
    if let .label l := code[i]! then at_ := at_.insert l i
  return at_

/-- The first instruction that runs at or after an index. -/
def firstRun (code : Array RInstr) (i : Nat) : Option Nat :=
  (List.range (code.size - i)).findSome? fun k => if code[i + k]!.runs then some (i + k) else none

/-- Where a jump to a label ends up, through unconditional jumps. -/
def finalLabel (code : Array RInstr) (at_ : Std.HashMap Nat Nat) (l : Nat) : Nat → Nat
  | 0 => l
  | fuel + 1 => match at_[l]? >>= firstRun code with
    | some j => match code[j]! with
      | .i .jmp [.lab16 m] _ => if m == l then l else finalLabel code at_ m fuel
      | _ => l
    | none => l

/-- Jumps to unconditional jumps go where those go, and a jump to a return
returns. -/
def threadJumps (code : Array RInstr) : Array RInstr := Id.run do
  let at_ := labelIndex code
  let first := firstRun code
  let mut out := code.map (·.mapTargets (finalLabel code at_ · 8))
  for i in [0:out.size] do
    if let .i .jmp [.lab16 l] _ := out[i]! then
      if let some j := at_[l]? >>= first then
        if let .i r [] _ := out[j]! then
          if r == .ret || r == .retf then out := out.set! i (.i r [])
  return out

/-- A branch over a jump, to the instruction after that jump, is the jump
with the opposite condition: nothing but markers between them. -/
def invertBranches (code : Array RInstr) : Array RInstr := Id.run do
  let n := code.size
  let at_ := labelIndex code
  let first := firstRun code
  let mut code := code
  let mut drop := Array.replicate n false
  for i in [0:n] do
    let inverse : Option (Nat → RInstr) := match code[i]! with
      | .i .jz [c, .lab16 _] _ => some fun l => .i .jnz [c, .lab16 l]
      | .i .jnz [c, .lab16 _] _ => some fun l => .i .jz [c, .lab16 l]
      | .i (.jcmp cc) [a, b, .lab32 _] _ => some fun l => .i (.jcmp cc.negate) [a, b, .lab32 l]
      | .i (.jcmpi cc) [a, b, .lab32 _] _ => some fun l => .i (.jcmpi cc.negate) [a, b, .lab32 l]
      | _ => none
    let target := match code[i]! with
      | .i _ fs _ => (fs.filterMap Fld.label?).head?
      | _ => none
    if let (some inv, some l1) := (inverse, target) then
      if let some j := first (i + 1) then
        if let .i .jmp [.lab16 l2] _ := code[j]! then
          let quiet (a b : Nat) : Bool := (List.range (b - a)).all fun k => match code[a + k]! with
            | .label _ => false
            | ri => !ri.runs
          if let some k := at_[l1]? then
            if !drop[i]! && !drop[j]! && quiet (i + 1) j && k > j &&
                ((List.range (k - j - 1)).all fun m => !code[j + 1 + m]!.runs) then
              code := code.set! i (inv l2)
              drop := drop.set! j true
  return compact code drop

/-- A jump to the next instruction goes: only labels and markers between. -/
def dropNextJumps (code : Array RInstr) : Array RInstr := Id.run do
  let n := code.size
  let at_ := labelIndex code
  let mut drop := Array.replicate n false
  for i in [0:n] do
    if let .i .jmp [.lab16 l] _ := code[i]! then
      if let some j := at_[l]? then
        if j > i && ((List.range (j - i - 1)).all fun k => !code[i + 1 + k]!.runs) then
          drop := drop.set! i true
  return compact code drop

/-- Code that nothing reaches goes. -/
def dropUnreached (code : Array RInstr) : Array RInstr := Id.run do
  let n := code.size
  let succs := successors code
  let mut seen := Array.replicate n false
  let mut work : List Nat := if n > 0 then [0] else []
  -- Every edge pushes at most once.
  for _ in [0:succs.foldl (fun k s => k + s.length) 0 + 2] do
    match work with
    | [] => break
    | i :: rest =>
      work := rest
      if seen[i]! then continue
      seen := seen.set! i true
      for t in succs[i]! do
        unless seen[t]! do work := t :: work
  if !work.isEmpty then return code
  return compact code ((List.range n).toArray.map fun i => code[i]!.runs && !seen[i]!)

/-- Jumps go as directly as they can, and code nothing reaches goes. -/
def cleanJumps (code : Array RInstr) : Array RInstr :=
  dropUnreached (dropNextJumps (invertBranches (threadJumps code)))

/-- The windows a function's code needs, objects and words: up to the last
slot any instruction names, or a call's arguments and results, or the
function's own parameters and results, whichever is further. Lowering
counts the stack's deepest positions above every local, and parameters
twice; what the cleanup leaves usually needs far fewer, which makes the
frames of the call stack denser, and the collectors walk less. -/
def windows (sg : Sigs) (code : Array RInstr) (np : Nat × Nat) : Nat × Nat :=
  code.foldl (init := (Nat.max np.1 sg.rets.1, Nat.max np.2 sg.rets.2)) fun (r, w) ri =>
    let e := ri.eff sg
    let fields := match ri with
      | .i _ fs _ => fs.filterMap Fld.slot?
      | .tcase n _ => [(true, n)]
      | _ => []
    (fields ++ e.uses ++ e.defs).foldl (fun (r, w) (isR, n) =>
      if isR then (Nat.max r (n + 1), w) else (r, Nat.max w (n + 1))) (r, w)

/-- The code, optimized until nothing changes (or a few rounds: each may
find what the one before made possible, as a copy of a copy). -/
def optimize (sg : Sigs) (code : Array RInstr) (nr nw : Nat) : Array RInstr := Id.run do
  let mut code := code
  for _ in [0:8] do
    let next := cleanJumps (combine sg (propagate sg (coalesce sg code nr nw) nr nw) nr nw)
    if next == code then break
    code := next
  return code

end T1k.Gen
