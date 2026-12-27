-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Analysis.Flow

/-!
# Dumps

Canonical text forms of what an implementation of T1K makes of a program,
which comp prints too, so that each of its modules can be compared with
spec's on every test before the rest of it exists (`docs/dumps.md`):

* `tokens`: the tokens of a source, as the lexer reads them;
* `code`: after interpreting the sources, the functions they registered,
  with their code, and the objects that code refers to;
* `analysis`: the call graph the analysis finds from an entry point.

Nothing in them depends on how an implementation numbers what it makes:
types are named, and objects are numbered `@0`, `@1`, ... in the order the
dump first mentions them.
-/

namespace T1k.Dump

def hexByte (b : UInt8) : String :=
  let d (n : Nat) : Char := if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)
  String.ofList [d (b.toNat / 16), d (b.toNat % 16)]

/-- Bytes as a quoted string: printable ASCII as itself, but `"` and `\`
escaped, and every other byte as `\xHH`. -/
def quote (b : ByteArray) : String := Id.run do
  let mut s := "\""
  for x in b.toList do
    if x == 34 then s := s ++ "\\\""
    else if x == 92 then s := s ++ "\\\\"
    else if 32 ≤ x && x ≤ 126 then s := s.push (Char.ofNat x.toNat)
    else s := s ++ "\\x" ++ hexByte x
  return s ++ "\""

/-! ## Tokens -/

def token : Token → String
  | .word s => s!"word {s}"
  | .str b => s!"string {quote b}"
  | .char c => s!"char {c}"
  | .punct c => s!"punct {c}"

/-- The tokens of a source, one per line: `LINE:COL KIND TEXT`. -/
def tokens (file : String) (src : ByteArray) : Except String String := do
  let mut l := Lexer.ofBytes file src
  let mut out := ""
  for _ in [0:src.size + 1] do
    match l.next with
    | .error e => throw s!"{file}:{e.pos}: {e.msg}"
    | .ok (none, _) => return out
    | .ok (some (t, p), l') =>
      l := l'
      out := out ++ s!"{p} {token t}\n"
  return out

/-! ## Code -/

/-- What the dump has said so far: the number of each object it mentioned,
and the objects whose contents it has yet to print. -/
structure Namer where
  ids : Std.HashMap Addr Nat := {}
  pending : Array Addr := #[]

abbrev DumpM := StateT Namer (Except String)

def obj (a : Addr) : DumpM String := do
  let n ← get
  match n.ids[a]? with
  | some i => return s!"@{i}"
  | none =>
    let i := n.ids.size
    set { n with ids := n.ids.insert a i, pending := n.pending.push a }
    return s!"@{i}"

def value (m : Machine) : Value → DumpM String
  | .bool b => return s!"bool {b}"
  | .int n => return s!"int {n}"
  | .word k x => return s!"{k.name} {Arith.toInt k x}"
  | .type t => return s!"type {m.types.name t}"
  | .ref a ro => do
    let name ← obj a
    return name ++ (if ro then " readonly" else "")

def slot (m : Machine) : Slot → DumpM String
  | some v => value m v
  | none => return "uninitialized"

/-- Lean's rendering of a value, without the namespaces of its names. -/
def bare {α : Type} [Repr α] (x : α) : String := Id.run do
  let s := reprStr x
  let mut out := ""
  let mut word := ""
  for c in s.toList do
    if c.isAlphanum || c == '.' || c == '_' then word := word.push c
    else
      out := out ++ ((word.splitOn ".").getLast!)
      word := ""
      out := out.push c
  return out ++ ((word.splitOn ".").getLast!)

def prim (m : Machine) (p : Prim) : DumpM String := do
  let tn := m.types.name
  match p with
  | .pushType t => return s!"pushType {tn t}"
  | .fieldGet o i => return s!"fieldGet {tn o} {i}"
  | .fieldPut o i => return s!"fieldPut {tn o} {i}"
  | .fieldClear o i init => return s!"fieldClear {tn o} {i} {← slot m init}"
  | .fieldTest o i => return s!"fieldTest {tn o} {i}"
  | .embedRef o i => return s!"embedRef {tn o} {i}"
  | .fieldsGet o i => return s!"fieldsGet {tn o} {i}"
  | .fieldsPut o i => return s!"fieldsPut {tn o} {i}"
  | .fieldsClear o i init => return s!"fieldsClear {tn o} {i} {← slot m init}"
  | .fieldsTest o i => return s!"fieldsTest {tn o} {i}"
  | .embedsRef o i => return s!"embedsRef {tn o} {i}"
  | .arrayView o i aty => return s!"arrayView {tn o} {i} {tn aty}"
  | .arrMake t => return s!"arrMake {tn t}"
  | .arrSub t => return s!"arrSub {tn t}"
  | .arrCopy t => return s!"arrCopy {tn t}"
  | .arrIsInit t => return s!"arrIsInit {tn t}"
  | .arrLength t => return s!"arrLength {tn t}"
  | .arrGet t => return s!"arrGet {tn t}"
  | .arrPut t => return s!"arrPut {tn t}"
  | .arrClear t => return s!"arrClear {tn t}"
  | .arrIsEltInit t => return s!"arrIsEltInit {tn t}"
  | .arrRef t => return s!"arrRef {tn t}"
  | .copy t => return s!"copy {tn t}"
  | .arrMakeIn t => return s!"arrMakeIn {tn t}"
  | .slotGet c n => return s!"slotGet {← obj c} {n}"
  | .slotPut c t => return s!"slotPut {← obj c} {tn t}"
  | .chunkGet c n => return s!"chunkGet {← obj c} {n}"
  | .chunkPut c t => return s!"chunkPut {← obj c} {tn t}"
  | .chunkView c aty => return s!"chunkView {← obj c} {tn aty}"
  | p => return bare p

/-- The name and parameters of every registered function. -/
def registrations (m : Machine) : Std.HashMap FnId String := Id.run do
  let mut names : Std.HashMap FnId String := {}
  for (n, regs) in m.registry.byName.toList do
    for r in regs do
      let imm := if r.immediate then " immediate" else ""
      names := names.insert r.fn s!"{n} ({Dispatch.describeTypes m.types r.types}){imm}"
  return names

def op (m : Machine) (names : Std.HashMap FnId String) : Op → DumpM String
  | .call n => return s!"call {n}"
  | .callFn f => return s!"callfn {names.getD f s!"#{f}"}"
  | .const v => return s!"const {← value m v}"
  | .getLocal i => return s!"getlocal {i}"
  | .putLocal i t => return s!"putlocal {i} {m.types.name t}"
  | .getLocalIdx a => return s!"getlocalidx {a}"
  | .putLocalIdx a t => return s!"putlocalidx {a} {m.types.name t}"
  | .refLocal i => return s!"reflocal {i}"
  | .refLocalIdx a => return s!"reflocalidx {a}"
  | .viewLocal a t => return s!"viewlocal {a} {m.types.name t}"
  | .jump t => return s!"jump {t}"
  | .jumpIf t => return s!"jumpif {t}"
  | .jumpIfNot t => return s!"jumpifnot {t}"
  | .ret => return "ret"
  | .prim p => return s!"prim {← prim m p}"

def fn (m : Machine) (names : Std.HashMap FnId String) (f : FnId) : DumpM String := do
  let head := names.getD f s!"#{f}"
  match m.fns[f]? with
  | some (.prim _ p) => return s!"fn {head} = {← prim m p}\n"
  | some (.code c) =>
    let mut out := s!"fn {head}\n"
    unless c.localTypes.isEmpty do
      out := out ++ "  locals " ++ " ".intercalate (c.localTypes.toList.map m.types.name) ++ "\n"
    for la in c.arrays do
      out := out ++ s!"  array {la.name} {la.len} {m.types.name la.elem}{if la.embedded then " embedded" else ""}\n"
    for t in c.embedTypes do
      out := out ++ s!"  instance {m.types.name t}\n"
    for i in [0:c.ops.size] do
      out := out ++ s!"  {i} {← op m names c.ops[i]!}\n"
    return out
  | none => throw s!"invalid function {f}"

/-- The contents of an object, on the lines after its number. -/
def contents (m : Machine) (a : Addr) : DumpM String := do
  let h := m.heap
  match h.objs[a]? with
  | some (.bytes b) => return s!"bytes {quote b}\n"
  | some (.chunk slots) =>
    let mut out := s!"chunk {slots.size}\n"
    for x in slots do out := out ++ s!"  {← slot m x}\n"
    return out
  | some (.struct t fields embeds arrays) =>
    let mut out := s!"struct {m.types.name t}\n"
    for x in fields do out := out ++ s!"  field {← slot m x}\n"
    for e in embeds do out := out ++ s!"  instance {← obj e}\n"
    for c in arrays do out := out ++ s!"  array {← obj c}\n"
    return out
  | some (.array t none) => return s!"array {m.types.name t} uninitialized\n"
  | some (.array t (some v)) =>
    return s!"array {m.types.name t} {← obj v.chunk} {v.off} {v.len}{if v.ro then " readonly" else ""}\n"
  | some (.arena t used) => return s!"arena {m.types.name t} {used}\n"
  | none => throw s!"invalid address {a}"

/-- The functions registered from `first` on, in the order they were, then
every object they refer to, directly or not, in the order they were first
mentioned. -/
def code (m : Machine) (first : FnId) : Except String String := do
  let names := registrations m
  let go : DumpM String := do
    let mut out := ""
    for f in [first:m.fns.size] do
      if names.contains f then out := out ++ (← fn m names f)
    let mut done := 0
    for _ in [0:m.heap.objs.size + 1] do
      let n ← get
      if h : done < n.pending.size then
        let a := n.pending[done]
        out := out ++ s!"object @{done} {← contents m a}"
        done := done + 1
      else break
    return out
  return (← go.run {}).1

/-! ## Analysis -/

open Analysis in
/-- An abstract value, with the nodes of frame and arena regions renumbered
as the dump numbers them, and heap sites named by function. -/
def aval (m : Machine) (num : NodeId → String) (v : AVal) : String :=
  let tn := m.types.name
  let region := match v.region with
    | .value => ""
    | .static => " static"
    | .heap f pc => s!" heap {(m.fns[f]?.map Fn.name).getD "?"} {pc}"
    | .frame n k => s!" frame {num n} {k}"
    | .arena n k => s!" arena {num n} {k}"
  let ofType := match v.ofType with | some t => s!" of {tn t}" | none => ""
  let lit := match v.lit with | some k => s!" = {k}" | none => ""
  s!"{tn v.ty}{ofType}{lit}{region}{if v.ro then " readonly" else ""}"

open Analysis in
/-- A set of abstract values, in the order of their text. -/
def aset (m : Machine) (num : NodeId → String) (s : ASet) : String :=
  "{" ++ ", ".intercalate ((s.vals.toList.map (aval m num)).toArray.qsort (· < ·)).toList ++ "}"

open Analysis in
/-- The calls a node makes, in the order of its code. -/
def calls (x : Analysis.Node) : Array ((Nat × FnId) × Analysis.NodeId) :=
  x.children.qsort fun a b => a.1.1 < b.1.1 || (a.1.1 == b.1.1 && a.1.2 < b.1.2)

open Analysis in
/-- The call graph of an analysis: its nodes as the calls reach them from
the entry point, depth first in the order of the code, each as `node @N
FUNCTION`, its key (`key` and a set per slot, top first), the calls it
makes (`call OPCODE FUNCTION @N`) and what it returns (`returns` and a set
per slot, or `returns nothing`). -/
def analysis (r : Result) : String := Id.run do
  let live : Std.HashSet NodeId := r.order.foldl (·.insert ·) {}
  let mut seen : Std.HashSet NodeId := {}
  let mut nodes : Array NodeId := #[]
  let mut todo : List NodeId := r.order[0]?.toList
  -- Each call pushes its node once.
  for _ in [0:r.nodes.foldl (fun k x => k + x.children.size) 1] do
    let n :: rest := todo | break
    todo := rest
    if seen.contains n then continue
    seen := seen.insert n
    nodes := nodes.push n
    todo := ((calls r.nodes[n]!).toList.map (·.2)).filter live.contains ++ todo
  let index : Std.HashMap NodeId Nat := nodes.zipIdx.foldl (fun acc (n, i) => acc.insert n i) {}
  let num (n : NodeId) : String := match index[n]? with
    | some i => s!"@{i}"
    | none => "@?"
  -- The sets after a word, each after a space.
  let sets (st : AStack) : String := String.join (st.map (" " ++ aset r.m num ·))
  let mut out := ""
  for n in nodes do
    let x := r.nodes[n]!
    out := out ++ s!"node {num n} {x.code.name}\n  key{sets x.key}\n"
    for ((pc, f), k) in calls x do
      out := out ++ s!"  call {pc} {(r.m.fns[f]?.map Fn.name).getD "?"} {num k}\n"
    out := out ++ match x.ret with
      | some st => s!"  returns{sets st}\n"
      | none => "  returns nothing\n"
  return out

end T1k.Dump
