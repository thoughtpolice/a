-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Select

/-!
# Writing a compiled program as C

A compiled program becomes one standalone C file (`docs/design.md`,
section 6.3), which holds the runtime (`rt/t1k.h`, `rt/gc_portable.c`,
`rt/gc_c4.c` and `rt/vm.c`, whose text the caller supplies), all of it
static, so that it needs nothing else and links with anything. In order:

1. a banner, then the runtime's types and host interface, with what the
   collectors share, and for a program that allocates, the collectors:
   the portable one, in a region the host gives, and the concurrent one,
   in the system's memory, on Linux (`docs/gc.md`);
2. the program: its configuration and opcode macros, a C structure per
   structure type (with static assertions that the C compiler lays it out
   as `T1k.Gen.Layout` did for the target), the bytecode as a commented
   listing, the tables, the static objects and the constants;
3. the VM loop;
4. the context type and the host interface, named after a prefix:

```c
typedef struct { t1k_vm vm; ... } prog_ctx;
void prog_start_main(prog_ctx *ctx);
int prog_run(prog_ctx *ctx);
int prog_heap(prog_ctx *ctx, const t1k_heap_config *config);
void prog_heap_stats(prog_ctx *ctx, t1k_heap_stats *stats);
void prog_stop(prog_ctx *ctx);
```

With `cMain` set, the file also gets a C `main` that runs the first entry
point with standard input and output as its ports. The header a host in
another C file includes is standalone too: the runtime's types, the
context type and the prototypes.

The C is meant to be read: names come from the program (structures and
their members are named after its types and elements, static objects are
numbered in order), strings are string literals, tables use designated
initializers without their zero fields, identical runs of table entries
are shared, and the bytecode is listed an instruction a line, with what
each does.
-/

namespace T1k.Gen

/-! ## Text -/

/-- The runtime's text: its four files, and its SPDX lines, which a C
file states once rather than per file. -/
structure Runtime where
  types : String
  /-- `t1k.h` without its `T1K_RUNTIME` part, for a program's header. -/
  iface : String
  portable : String
  c4 : String
  vm : String
  license : List String
  /-- The version of the host interface, `T1K_ABI`. -/
  abi : String
  deriving Inhabited

/-- The runtime from the text of `t1k.h`, `gc_portable.c`, `gc_c4.c` and
`vm.c`. -/
def Runtime.ofFiles (header portable c4 vm : String) : Runtime :=
  let spdx (l : String) : Bool := l.startsWith "// SPDX-"
  let body (s : String) : String :=
    let lines := (s.splitOn "\n").filter (!spdx ·)
    "\n".intercalate (lines.dropWhile (·.trimAscii.isEmpty))
  -- The lines from `#ifdef T1K_RUNTIME` to its `#endif`, dropped.
  let (pub, _) := (header.splitOn "\n").foldl (init := (#[], false))
    fun ((acc, inside) : Array String × Bool) l =>
      if l == "#ifdef T1K_RUNTIME" then (acc, true)
      else if l == "#endif /* T1K_RUNTIME */" then (acc, false)
      else if inside then (acc, true) else (acc.push l, false)
  let abi := ((header.splitOn "\n").findSome? fun l =>
    if l.startsWith "#define T1K_ABI " then some (l.drop 16 |>.toString |>.trimAscii |>.toString)
    else none).getD "0"
  { types := body header, iface := body ("\n".intercalate pub.toList), portable := body portable,
    c4 := body c4, vm := body vm,
    license := ((header.splitOn "\n").filter spdx).map (·.drop 3 |>.toString), abi }

/-- What the host interface is called, whether to add a C `main`, and what
the banner says. -/
structure EmitOptions where
  cPrefix : String := "prog"
  cMain : Bool := false
  /-- The name of the C file, for the banner. -/
  fileName : Option String := none
  deriving Inhabited

/-- A C identifier from a T1K name: letters, digits and underscores kept,
the rest replaced, and the namespace dropped. -/
def cIdent (s : String) : String :=
  let raw := (s.splitOn "::").getLast!
  String.ofList (raw.toList.map fun c => if c.isAlphanum || c == '_' then c else '_')

def cKeywords : List String :=
  ["auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else",
   "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long", "register",
   "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch",
   "typedef", "union", "unsigned", "void", "volatile", "while", "_Bool", "_Complex",
   "_Imaginary", "_Alignas", "_Alignof", "_Atomic", "_Generic", "_Noreturn",
   "_Static_assert", "_Thread_local"]

/-- A C string literal, cut into pieces of at most `width` characters when
long (C joins literals in a row). The escapes keep it ASCII, and a `?`
after a `?` is escaped, so that no trigraph forms. -/
def cStringPieces (s : String) (width : Nat) : List String := Id.run do
  let mut pieces : Array String := #[]
  let mut cur := ""
  let mut prev := ' '
  for c in s.toList do
    let e :=
      if c == '"' || c == '\\' then "\\" ++ c.toString
      else if c == '?' && prev == '?' then "\\?"
      else if c.toNat < 32 || c.toNat > 126 then
        "\\" ++ String.ofList ((Nat.toDigits 8 (c.toNat % 256)).reverse ++ ['0', '0', '0'] |>.take 3).reverse
      else c.toString
    if cur.length + e.length > width then
      pieces := pieces.push cur
      cur := ""
    cur := cur ++ e
    prev := c
  pieces := pieces.push cur
  return pieces.toList.map fun p => "\"" ++ p ++ "\""

/-- A C string literal. -/
def cString (s : String) : String := " ".intercalate (cStringPieces s 1000)

/-- Text for inside a C comment: neither `*/`, which would end it, nor
`/*`, which compilers warn about. -/
def cComment (s : String) : String := (s.replace "*/" "*\\/").replace "/*" "/\\*"

def plural (n : Nat) (word : String) : String :=
  s!"{n} {word}" ++ (if n == 1 then "" else "s")

def tabs (n : Nat) : String := String.ofList (List.replicate n '\t')

/-- A C declaration: the type, then the name (after a space, unless the
type ends with a star). -/
def declare (ty name : String) : String :=
  if ty.endsWith "*" then ty ++ name else ty ++ " " ++ name

/-- Words wrapped into lines of a comment, at most `width` columns. -/
def wrapComment (text : String) (width : Nat := 76) : String := Id.run do
  let mut lines : Array String := #[]
  let mut cur := " *"
  for word in (text.splitOn " ").filter (· != "") do
    if cur.length + 1 + word.length > width && cur != " *" then
      lines := lines.push cur
      cur := " *"
    cur := cur ++ " " ++ word
  lines := lines.push cur
  return "/*\n" ++ "\n".intercalate lines.toList ++ "\n */"

/-- Pads text with spaces to a width. -/
def padTo (s : String) (w : Nat) : String :=
  s ++ String.ofList (List.replicate (w - s.length) ' ')

def padLeft (s : String) (w : Nat) : String :=
  String.ofList (List.replicate (w - s.length) ' ') ++ s

/-- The finished text: no trailing spaces, no runs of blank lines, one
newline at the end. -/
def tidy (s : String) : String := Id.run do
  let mut out : Array String := #[]
  let mut blank := true
  for l in s.splitOn "\n" do
    let l := l.trimAsciiEnd.toString
    if l.isEmpty then
      unless blank do out := out.push l
      blank := true
    else
      out := out.push l
      blank := false
  while out.back? == some "" do out := out.pop
  return "\n".intercalate out.toList ++ "\n"

/-! ## Initializers

C initializers as trees, written on one line when they fit and over
several otherwise. -/

inductive CInit
  | leaf (s : String)
  /-- Items, each with its designator (`.x` or `[3]`) if any. -/
  | group (items : List (Option String × CInit))
  deriving Inhabited

namespace CInit

def width : Nat := 100

def designated (d : Option String) (s : String) : String :=
  match d with
  | some d => d ++ " = " ++ s
  | none => s

/-- The initializer on one line; `fuel` bounds the nesting. -/
def flat : Nat → CInit → String
  | 0, _ => "..."
  | _ + 1, .leaf s => s
  | _ + 1, .group [] => "{ 0 }"
  | fuel + 1, .group items =>
    "{ " ++ ", ".intercalate (items.map fun (d, i) => designated d (flat fuel i)) ++ " }"

def isLeaf : CInit → Bool
  | .leaf _ => true
  | .group _ => false

/-- The initializer, starting at column `col` of a line indented `indent`
tabs: on one line if it fits, else an item a line, or leaves packed as
many to a line as fit; `fuel` bounds the nesting. -/
def renderAt : Nat → Nat → Nat → CInit → String
  | 0, _, _, _ => "..."
  | _ + 1, _, _, .leaf s => s
  | fuel + 1, indent, col, .group items =>
    let one := flat (fuel + 1) (.group items)
    if col + one.length ≤ width then one
    else
      let inner := indent + 1
      let lead := tabs inner
      if items.all fun (d, i) => d.isNone && i.isLeaf then
        -- Leaves: packed.
        let (lines, cur) := items.foldl (init := ((#[] : Array String), "")) fun (ls, cur) (_, i) =>
          let piece := flat fuel i ++ ","
          if cur.isEmpty then (ls, piece)
          else if inner * 8 + cur.length + 1 + piece.length ≤ width then (ls, cur ++ " " ++ piece)
          else (ls.push cur, piece)
        let lines := if cur.isEmpty then lines else lines.push cur
        "{\n" ++ String.join (lines.toList.map (lead ++ · ++ "\n")) ++ tabs indent ++ "}"
      else
        "{\n" ++ String.join (items.map fun (d, i) =>
          let pre := if d.isSome then designated d "" else ""
          lead ++ pre ++ renderAt fuel inner (inner * 8 + pre.length) i ++ ",\n") ++ tabs indent ++ "}"

def render (indent col : Nat) (i : CInit) : String := renderAt 64 indent col i

end CInit

/-- Interns a run of entries in a table: where an identical run starts, or
where the run is added. -/
def intern (table : Array String) (run : Array String) : Array String × Nat := Id.run do
  if run.isEmpty then return (table, 0)
  for start in [0:table.size + 1 - Nat.min run.size (table.size + 1)] do
    if (List.range run.size).all fun i => table[start + i]? == run[i]? then return (table, start)
  return (table ++ run, table.size)

/-! ## Names -/

/-- The C names of a program's types, members and static objects. -/
structure Naming where
  tags : Std.HashMap TypeId String := {}
  members : Std.HashMap TypeId (Array String) := {}
  objs : Std.HashMap Addr String := {}
  deriving Inhabited

/-- Writing a program: its tables, layouts and names at hand. -/
structure Writer where
  p : Program
  tg : Target
  L : Layouts
  ts : Types
  naming : Naming := {}

namespace Writer

def typeIdx (w : Writer) (t : TypeId) : Except String Nat :=
  match w.p.types.findIdx? (· == t) with
  | some i => .ok i
  | none => .error s!"type {w.ts.name t} has no descriptor"

def typeRef (w : Writer) (t : TypeId) : Except String String := do
  return s!"&t1k_types[{← w.typeIdx t}]"

def tag (w : Writer) (t : TypeId) : String := w.naming.tags.getD t s!"t1s_{t}"

def memberName (w : Writer) (t : TypeId) (j : Nat) : String :=
  ((w.naming.members.getD t #[])[j]?).getD s!"m{j}"

def objName (w : Writer) (a : Addr) : String := w.naming.objs.getD a s!"t1k_obj_{a}"

/-- The C type of an instance of a structure or array type. -/
def instType (w : Writer) (t : TypeId) : String :=
  if w.ts.isArray t then "t1k_array" else s!"struct {w.tag t}"

/-- The C expression of a static object. -/
def homeC (w : Writer) : Home → String
  | .top a => w.objName a
  | .chunk c => w.objName c
  | .member h t j => homeC w h ++ "." ++ w.memberName t j
  | .index h k => homeC w h ++ s!"[{k}]"

def home (w : Writer) (a : Addr) : String := w.homeC (w.p.image.home a)

/-- The structure types of the descriptor table, each after the types it
embeds, as C needs. -/
def structOrder (w : Writer) : Except String (Array TypeId) := do
  let structs := w.p.types.filter (w.L.struct? · |>.isSome)
  let mut done : Array TypeId := #[]
  for _ in [0:structs.size + 1] do
    for t in structs do
      unless done.contains t do
        let deps := (← w.L.embedded t).toList.map (·.2.1) |>.filter (structs.contains ·)
        if deps.all done.contains then done := done.push t
  if done.size != structs.size then throw "embedding cycle in the descriptor table"
  return done

/-- Names for the structures and their members: from the program's names,
made into C identifiers that clash with nothing. -/
def nameTypes (w : Writer) : Except String Writer := do
  let mut tags : Std.HashMap TypeId String := {}
  let mut taken : List String := []
  let mut members : Std.HashMap TypeId (Array String) := {}
  for t in ← w.structOrder do
    let base := "t1s_" ++ cIdent (w.ts.name t)
    let tg := if taken.contains base then s!"{base}_{t}" else base
    taken := tg :: taken
    tags := tags.insert t tg
    let elts := (w.ts.get t).elts
    let mut names : Array String := #[]
    for j in [0:elts.size] do
      let mut n := cIdent elts[j]!.name
      if n.isEmpty || (n.front.isDigit) then n := "m" ++ n
      if cKeywords.contains n || n == "hdr" then n := n ++ "_"
      if names.contains n then n := s!"{n}_{j}"
      names := names.push n
    members := members.insert t names
  return { w with naming := { w.naming with tags, members } }

/-! ## Structures -/

/-- The C declaration of element `j` of a structure. -/
def member (w : Writer) (t : TypeId) (j : Nat) : EltKind → String
  | .field ft => declare (cType w.tg (Sto.ofType ft)) (w.memberName t j) ++ ";"
  | .fields n ft => declare (cType w.tg (Sto.ofType ft)) (w.memberName t j) ++ s!"[{n}];"
  | .embed et _ => s!"{w.instType et} {w.memberName t j};"
  | .embeds n et => s!"{w.instType et} {w.memberName t j}[{n}];"

/-- The C structure of a type and the assertion that C lays it out as we do. -/
def structDef (w : Writer) (t : TypeId) : Except String String := do
  let l ← w.L.struct t
  let elts := (w.ts.get t).elts
  let tg := w.tag t
  let mut lines := #[s!"/* {cComment (w.ts.name t)} */", s!"struct {tg} \{",
    "\tconst t1k_type *hdr;"]
  for j in [0:elts.size] do
    lines := lines.push ("\t" ++ w.member t j elts[j]!.kind)
  lines := lines.push "};"
  lines := lines.push s!"_Static_assert(sizeof(struct {tg}) == {l.size}"
  for j in [0:elts.size] do
    lines := lines.push s!"\t&& offsetof(struct {tg}, {w.memberName t j}) == {l.offsets[j]!}"
  lines := lines.modify (lines.size - 1) (· ++ ",")
  lines := lines.push s!"\t\"t1k: struct {tg} is not laid out for the target (see t1k --target)\");"
  return "\n".intercalate lines.toList

/-! ## Static objects -/

/-- A slot of class `s` holding `x`; `none` for a zero or null one. -/
def slotInit (w : Writer) (s : Sto) (x : Slot) : Except String (Option String) := do
  match x with
  | none => return none
  | some v =>
    match v, s with
    | .ref r _, .ref => return some s!"(void *)&{w.home r}"
    | .type t, .ref => return some s!"(void *){← w.typeRef t}"
    | v, s =>
      match valueNum v with
      | some n => if s != .ref then return (if n == 0 then none else some (cNum w.tg s n))
                  else throw "integer in a reference slot"
      | none => throw "reference in an integer slot"

/-- The C address of element `off` of an object's storage. -/
def dataRef (w : Writer) (c : Addr) (off : Nat) : String :=
  let h := w.home c
  if off == 0 && w.p.image.isTop c then s!"(void *){h}" else s!"(void *)&{h}[{off}]"

/-- The initializer of a static structure or array instance; `fuel`
bounds the embedding depth. -/
def instInit (w : Writer) : Nat → Addr → Except String CInit
  | 0, _ => throw "static data nested too deep"
  | fuel + 1, a => do
    let h := w.p.m.heap
    match ← h.get a with
    | .array t view =>
      let mut items := [(some ".hdr", CInit.leaf (← w.typeRef t))]
      if let some v := view then
        items := items ++ [(some ".data", .leaf (w.dataRef v.chunk v.off)),
                           (some ".len", .leaf (toString v.len))]
      return .group items
    | .struct t fields embeds arrays =>
      let elts := (w.ts.get t).elts
      let mut items := [(some ".hdr", CInit.leaf (← w.typeRef t))]
      for j in [0:elts.size] do
        let e := elts[j]!
        let d := some ("." ++ w.memberName t j)
        match e.kind with
        | .field ft =>
          if let some x ← w.slotInit (Sto.ofType ft) fields[e.off]! then
            items := items ++ [(d, .leaf x)]
        | .embed _ _ => items := items ++ [(d, ← instInit w fuel embeds[e.off]!)]
        | .fields _ ft =>
          let xs ← (← h.chunkSlots arrays[e.off]!).toList.mapM (w.slotInit (Sto.ofType ft))
          unless xs.all (·.isNone) do
            items := items ++ [(d, .group (xs.map fun x => (none, .leaf (x.getD "0"))))]
        | .embeds _ _ =>
          let xs ← (← h.chunkSlots arrays[e.off]!).toList.mapM fun
            | some (.ref x _) => instInit w fuel x
            | _ => throw "embedded array of instances without its instances"
          items := items ++ [(d, .group (xs.map (none, ·)))]
      return .group items
    | .chunk _ | .bytes _ => throw "storage is not an instance"
    | .arena .. => throw "an arena cannot be static data"

/-- The top-level objects a static object's initializer refers to. -/
def refsOf (w : Writer) : Nat → Addr → Except String (List Addr)
  | 0, _ => return []
  | fuel + 1, a => do
    let h := w.p.m.heap
    let img := w.p.image
    let refs (slots : Array Slot) : List Addr :=
      slots.toList.filterMap fun | some (.ref r _) => some (img.topOf r) | _ => none
    match ← h.get a with
    | .array _ view => return (view.map (img.topOf ·.chunk)).toList
    | .struct t fields embeds arrays =>
      let mut out := refs fields
      for e in (w.ts.get t).elts do
        match e.kind with
        | .embed _ _ => out := out ++ (← refsOf w fuel embeds[e.off]!)
        | .fields _ _ => out := out ++ refs (← h.chunkSlots arrays[e.off]!)
        | .embeds _ _ =>
          -- The instances themselves, which are part of this object.
          for s in ← h.chunkSlots arrays[e.off]! do
            if let some (.ref x _) := s then out := out ++ (← refsOf w fuel x)
        | .field _ => pure ()
      return out
    | .arena .. | .bytes _ => return []
    | .chunk slots =>
      match img.chunks[a]? with
      | some (_, true) =>
        let mut out := []
        for s in slots do
          if let some (.ref x _) := s then out := out ++ (← refsOf w fuel x)
        return out
      | _ => return refs slots

/-- The top-level static objects in the order C needs them, each after the
ones it refers to, and those referred to before they are defined, which
are declared ahead. A depth-first walk; `fuel` bounds its depth. -/
def staticOrder (w : Writer) (roots : List Addr) : Except String (Array Addr × List Addr) := do
  let n := w.p.m.heap.objs.size + 1
  let rec visit : Nat → Addr → (Array Addr × List Addr × List Addr) →
      Except String (Array Addr × List Addr × List Addr)
    | 0, _, st => return st
    | fuel + 1, a, (done, onPath, ahead) => do
      if done.contains a then return (done, onPath, ahead)
      if onPath.contains a then return (done, onPath, if ahead.contains a then ahead else a :: ahead)
      let mut st := (done, a :: onPath, ahead)
      for d in ← w.refsOf n a do st ← visit fuel d st
      return (st.1.push a, onPath, st.2.2)
  let mut st : Array Addr × List Addr × List Addr := (#[], [], [])
  for r in roots do st ← visit n r st
  return (st.1, st.2.2.reverse)

/-- A top-level static object: its declaration and initializer. -/
def staticDef (w : Writer) (a : Addr) : Except String (String × String) := do
  let img := w.p.image
  let h := w.p.m.heap
  let fuel := h.objs.size + 1
  let name := w.objName a
  match ← h.get a with
  | .struct t .. | .array t _ =>
    let decl := s!"static const {w.instType t} {name}"
    return (decl, (← w.instInit fuel a).render 0 (decl.length + 4))
  | .arena .. => throw "an arena cannot be static data"
  -- `get` shows a chunk of bytes as its values.
  | .bytes _ => throw "storage of bytes"
  | .chunk slots =>
    let some (e, emb) := img.chunks[a]? | throw "storage without a type"
    let n := Nat.max 1 slots.size
    if emb then
      let xs ← slots.toList.mapM fun
        | some (.ref x _) => w.instInit fuel x
        | _ => throw "array of instances without its instances"
      let decl := s!"static const {w.instType e} {name}[{n}]"
      return (decl, (CInit.group (xs.map (none, ·))).render 0 (decl.length + 4))
    let s := Sto.ofType e
    let decl := "static const " ++ declare (cType w.tg s) name ++ s!"[{n}]"
    -- Bytes: a string literal, with room for the terminating null the
    -- literal brings, which the array views leave out.
    let bytes := slots.toList.filterMap fun
      | some (.word .u8 x) => some (Char.ofNat x.toNat)
      | _ => none
    if s == .word .u8 && bytes.length == slots.size then
      let decl := "static const " ++ declare (cType w.tg s) name ++ s!"[{slots.size + 1}]"
      return (decl, "\n\t".intercalate (cStringPieces (String.ofList bytes) 64))
    let xs ← slots.toList.mapM (w.slotInit s)
    return (decl, (CInit.group (xs.map fun x => (none, .leaf (x.getD "0")))).render 0 (decl.length + 4))

/-- Names the static objects in the order they are written, objects
`t1k_obj_N` and storage `t1k_data_N`, and shares what would be written
twice: storage, which is never a value, and views of arrays of bytes or
references, which `=` compares element by element. (Structures stay apart:
`=` compares their references.) Returns the objects to write. -/
def nameObjects (w : Writer) (order : Array Addr) : Except String (Writer × Array Addr) := do
  let mut w := w
  let mut kept : Array Addr := #[]
  let mut seen : Array (String × Addr) := #[]
  let mut no := 0
  let mut nd := 0
  for a in order do
    let chunk := w.p.image.chunks.contains a
    let shareable ← if chunk then pure true else
      match ← w.p.m.heap.get a with
      | .array t _ => pure (match (w.ts.get t).kind with | .array _ emb => !emb | _ => false)
      | _ => pure false
    let name := if chunk then s!"t1k_data_{nd}" else s!"t1k_obj_{no}"
    w := { w with naming := { w.naming with objs := w.naming.objs.insert a name } }
    if shareable then
      let (decl, init) ← w.staticDef a
      let key := decl.replace name "" ++ " = " ++ init
      match seen.find? (·.1 == key) with
      | some (_, c) =>
        w := { w with naming := { w.naming with objs := w.naming.objs.insert a (w.objName c) } }
        continue
      | none => seen := seen.push (key, a)
    kept := kept.push a
    if chunk then nd := nd + 1 else no := no + 1
  return (w, kept)

/-! ## The code listing -/

def stoName (s : Nat) : String :=
  (["u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "bool", "int", "ref"][s]?).getD s!"?{s}"

/-- What a constant is, for a comment: a string's text, a type's name, or
the object's C name. -/
def constText (w : Writer) (c : Nat) : String :=
  match w.p.consts[c]? with
  | some (.desc t) => "type " ++ w.ts.name t
  | some (.obj a) =>
    match w.p.m.heap.readBytes a with
    | .ok b =>
      match String.fromUTF8? b with
      | some s => cString (if s.length > 32 then (s.take 32).toString ++ "..." else s)
      | none => w.home a
    | .error _ =>
      match w.p.m.heap.typeOf a with
      | .ok t => w.ts.name t
      | .error _ => w.home a
  | none => s!"?{c}"

/-- A 32-bit word in hexadecimal, as C writes it. -/
def hexWord (x : UInt32) : String :=
  let d := Nat.toDigits 16 x.toNat
  "0x" ++ String.ofList (List.replicate (8 - d.length) '0' ++ d)

/-- An instruction, as its comment says it: its mnemonic, then its
operands (slots as `r3` and `w5`, jumps by the offset they go to), and
what it names (a function, an extern, a constant). -/
def describe (w : Writer) (target : Nat → Nat) : RInstr → String
  | .label _ | .note _ | .inl _ | .inlEnd => ""
  | .tcase slot cs =>
    let cases := cs.map fun (ty, l) =>
      s!"{(w.p.types[ty]?.map w.ts.name).getD "?"} {target l}"
    s!"TCASE r{slot}: " ++ ", ".intercalate cases
  | .i o fs _ =>
    let fld : Fld → String
      | .r n => s!"r{n}" | .w n => s!"w{n}" | .rs k => s!"rs{k}" | .ws k => s!"ws{k}"
      | .u8 v | .u16 v | .u32 v => toString v
      | .s8 v | .s16 v | .s32 v => toString v
      | .lab16 l | .lab32 l => s!"{target l}"
      | .fnAt g => toString ((w.p.offsets[g]?).getD 0)
    let shown := match o, fs with
      | .kw64, [d, .u32 lo, .u32 hi] =>
        [fld d, toString (signedBits 64 ((hi * 2 ^ 32 + lo : Nat) : Int))]
      | _, _ => fs.map fld
    let extra := match o, fs with
      | .call, [_, _, _, .fnAt g] | .callf, [_, _, _, .fnAt g] =>
        " " ++ ((w.p.fns[g]?).map (·.name)).getD s!"?{g}"
      | .extern, [_, _, .u32 e] => " " ++ ((w.p.m.externs[e]?).map (·.name)).getD s!"?{e}"
      | .kr, [_, .u16 c] | .newk, [_, .u16 c] => " " ++ w.constText c
      | .tostr, [_, _, .u8 k] | .print, [_, .u8 k] | .println, [_, .u8 k] => " " ++ stoName k
      | _, _ => ""
    o.name ++ (if shown.isEmpty then "" else " " ++ " ".intercalate shown) ++ extra

/-- The code: each function's instructions, a line each, with its words,
its offset in words and what it does; its size; and the notes
(`RInstr.note`) by offset. -/
def codeListing (w : Writer) (num : RO → Nat) :
    Except String (String × Nat × Array (Nat × String)) := do
  let total := w.p.code.size
  let width := (toString total).length
  let mut lines : Array String := #[]
  let mut notes : Array (Nat × String) := #[]
  for i in [0:w.p.fns.size] do
    let f := w.p.fns[i]!
    let base := w.p.offsets[i]!
    let listing ← assembleR num f.code fun g => (w.p.offsets[g]?).getD 0
    let labels := listing.toList.filterMap fun
      | (.label l, at_, _) => some (l, base + at_)
      | _ => none
    let target (l : Nat) : Nat := ((labels.find? (·.1 == l)).map (·.2)).getD 0
    unless lines.isEmpty do lines := lines.push ""
    lines := lines.push s!"\t/* {cComment f.name}: {f.nr} object and {f.nw} word slots */"
    let name (g : Nat) : String := cComment (((w.p.fns[g]?).map (·.name)).getD s!"?{g}")
    let mut inside : List Nat := []
    for (ins, at_, words) in listing do
      if let .note what := ins then notes := notes.push (base + at_, what)
      match ins with
      | .inl g =>
        inside := g :: inside
        lines := lines.push s!"\t/* {name g}, inlined: */"
      | .inlEnd =>
        if let some g := inside.head? then lines := lines.push s!"\t/* end of {name g} */"
        inside := inside.tail
      | _ => pure ()
      if words.isEmpty then continue
      let text := ", ".intercalate (words.map hexWord) ++ ","
      lines := lines.push s!"\t{padTo text 24} /* {padLeft (toString (base + at_)) width}  \
        {cComment (w.describe target ins)} */"
  return ("\n".intercalate lines.toList, total, notes)

/-! ## Externs and the host interface -/

/-- The pointer to an extern's C function, as a field of the program's
`prefix_externs`: it takes the host's user pointer, the parameters, then
pointers for the results when there are several. -/
def externField (w : Writer) (e : Extern) : String :=
  let cty (t : TypeId) := cType w.tg (Sto.ofType t)
  let params := e.params.toList.zipIdx.map fun ((t, j) : TypeId × Nat) => s!"{cty t} a{j}"
  let (ret, outs) := match e.results.toList with
    | [] => ("void", [])
    | [r] => (cty r, [])
    | rs => ("void", rs.zipIdx.map fun ((r, j) : TypeId × Nat) => s!"{cty r} *r{j}")
  s!"{ret} (*{e.cname})({", ".intercalate ("void *user" :: params ++ outs)})"

/-- The externs the program calls, by index. -/
def usedExterns (w : Writer) : List (Nat × Extern) :=
  let used := w.p.fns.toList.flatMap fun f => f.code.toList.filterMap fun
    | .i .extern [_, _, .u32 i] _ => some i
    | _ => none
  (List.range w.p.m.externs.size).filterMap fun i =>
    if used.contains i then w.p.m.externs[i]?.map (i, ·) else none

/-- The function the VM's `EXTERN` calls: each extern's arguments read into
C variables from the slots that hold them, objects from `r` and words from
`w`, in order; the call; the results written to the first word slots, in
their canonical form (`docs/vm.md`). -/
def externCall (w : Writer) (pre : String) : String := Id.run do
  let mut lines := #["static int", "t1k_extern_call(t1k_vm *vm, uint32_t e, void **r, uint64_t *w)", "{",
    s!"\tconst {pre}_externs *x = (const {pre}_externs *)vm->externs;", "",
    "\t(void)r;", "\t(void)w;", "\tswitch (e) {"]
  for (i, e) in w.usedExterns do
    lines := lines.push s!"\tcase {i}: \{\t/* {cComment e.name} */"
    for j in [0:e.params.size] do
      lines := lines.push s!"\t\t{cType w.tg (Sto.ofType e.params[j]!)} a{j};"
    for j in [0:e.results.size] do
      lines := lines.push s!"\t\t{cType w.tg (Sto.ofType e.results[j]!)} r{j};"
    lines := lines.push ""
    lines := lines.push s!"\t\tif (!x || !x->{e.cname}) \{"
    lines := lines.push (s!"\t\t\treturn t1k_abort(vm, T1K_ERR_EXTERN, " ++
      cString s!"{e.name}: the host gave no C function {e.cname}" ++ ");")
    lines := lines.push "\t\t}"
    let mut nr := 0
    let mut nw := 0
    for j in [0:e.params.size] do
      let s := Sto.ofType e.params[j]!
      if s == .ref then
        lines := lines.push s!"\t\ta{j} = r[{nr}];"
        nr := nr + 1
      else
        lines := lines.push s!"\t\ta{j} = ({cType w.tg s})w[{nw}];"
        nw := nw + 1
    let args := "vm->user" :: (List.range e.params.size).map (s!"a{·}")
    let outs := if e.results.size ≥ 2 then (List.range e.results.size).map (s!"&r{·}") else []
    let call := s!"x->{e.cname}({", ".intercalate (args ++ outs)});"
    lines := lines.push (if e.results.size == 1 then s!"\t\tr0 = {call}" else s!"\t\t{call}")
    for j in [0:e.results.size] do
      let s := Sto.ofType e.results[j]!
      let v := match s with
        | .bool => s!"r{j} != 0"
        | .int => s!"(uint64_t)(int64_t)r{j}"
        | .word k => if k.signed then s!"(uint64_t)(int64_t)r{j}" else s!"(uint64_t)r{j}"
        | .ref => s!"(uint64_t)0"
      lines := lines.push s!"\t\tw[{j}] = {v};"
    lines := lines.push "\t\tbreak;"
    lines := lines.push "\t}"
  lines := lines ++ #["\t}", "\treturn T1K_RUNNING;", "}"]
  return "\n".intercalate lines.toList

/-- The context type, with the bounds the analysis found. -/
def ctxType (w : Writer) (pre : String) : String :=
  let b := w.p.bounds
  let cell := 8
  wrapComment s!"The context of the program, all the memory it needs but its heap: \
    at most {plural b.os "object slot"} and {plural b.ws "word slot"} in its windows, \
    {plural b.rs "call"} deep, and {plural b.fs "byte"} of frames." ++ s!"
typedef struct \{
\tt1k_vm vm;
\tvoid *os[{b.os + 1}];
\tuint64_t ws[{b.ws + 1}];
\tt1k_ret rs[{b.rs + 1}];
\tt1k_cell fs[{(b.fs + cell - 1) / cell + 1}];
} {pre}_ctx;"

/-- The rest of what a host sees of the program, after its context: the
structure of its externs' functions, its entry points' indices, and its
descriptor. -/
def hostDecls (w : Writer) (pre : String) : Except String (List String) := do
  let externs := w.usedExterns
  let cnames := externs.map (·.2.cname)
  if let some n := cnames.find? (fun n => (cnames.filter (· == n)).length > 1) then
    throw s!"two externs name the C function {n}"
  let up := (cIdent pre).toUpper
  let ids := w.p.entries.toList.map fun (name, _) => s!"{up}_ENTRY_{(cIdent name).toUpper}"
  if let some n := ids.find? (fun n => (ids.filter (· == n)).length > 1) then
    throw s!"two entry points are both {n} in C"
  let ext := if externs.isEmpty then [] else
    [wrapComment s!"The C functions the program calls (extern), which its host gives in \
      t1k_config: any left null fails the program when it calls it." ++ "\ntypedef struct {\n" ++
      String.join (externs.map fun (_, e) => s!"\t{w.externField e};\n") ++ s!"} {pre}_externs;"]
  let entries := "/* The entry points, by index, for t1k_start. */\nenum {\n" ++
    String.join (ids.zipIdx.map fun (id, i) => s!"\t{id} = {i},\n") ++ "};"
  return ext ++ [entries,
    s!"/* The program, for t1k_init. */\nextern const t1k_program {pre}_program;"]

end Writer

/-! ## Files -/

/-- Table rows with a comment each, the comments lined up. -/
def commented (rows : Array (String × String)) : String :=
  let w := rows.foldl (fun n (r, _) => Nat.max n r.length) 0
  let w := if 8 + w > 100 then 0 else w
  String.join (rows.toList.map fun (r, c) => s!"\t{padTo r w} /* {c} */\n")

/-- A section heading. -/
def heading (title : String) : String :=
  "/*\n * " ++ title ++ "\n */"

def runtimeNote (rt : Runtime) (what : String) : String :=
  "/*\n * " ++ what ++ "\n" ++ String.join (rt.license.map (" * " ++ · ++ "\n")) ++ " */"

def entryList (p : Program) : String :=
  match p.entries.toList.map (cIdent ·.1) with
  | [e] => s!"the entry point {e}"
  | es => "the entry points " ++ ", ".intercalate es

/-- The header of a compiled program, for a host in another C file:
standalone, with the runtime's types. -/
def emitHeader (p : Program) (opts : EmitOptions) (rt : Runtime) : Except String String := do
  let w : Writer := { p, tg := p.m.target, L := p.L, ts := p.m.types }
  let pre := opts.cPrefix
  let guard := (cIdent pre).toUpper ++ "_H"
  return tidy <| "\n\n".intercalate ([
    s!"/*\n * The interface of {pre}, a program compiled by t1k from {entryList p}.\n * Do not edit.\n */",
    s!"#ifndef {guard}\n#define {guard}",
    runtimeNote rt "The T1K runtime's types and host interface (rt/t1k.h).",
    rt.iface,
    s!"#if T1K_ABI != {rt.abi}\n#error \"{pre}: compiled with another version of the T1K runtime\"\n#endif",
    heading "The program.",
    w.ctxType pre] ++ (← w.hostDecls pre) ++ [
    s!"#endif /* {guard} */"])

def emit (p : Program) (opts : EmitOptions) (rt : Runtime) : Except String String := do
  let tg := p.m.target
  let w0 : Writer := { p, tg, L := p.L, ts := p.m.types }
  let w ← w0.nameTypes
  let roots := p.consts.toList.filterMap fun | .obj a => some (p.image.topOf a) | .desc _ => none
  let (order, ahead) ← w.staticOrder roots
  let (w, order) ← w.nameObjects order
  let pre := opts.cPrefix
  let mut out : Array String := #[]
  -- Banner.
  let file := opts.fileName.getD s!"{pre}.c"
  let exe := if file.endsWith ".c" then (file.take (file.length - 2)).toString else file
  let use := if opts.cMain then
      s!" * It has a main, which runs the program on standard input and output:\n" ++
      s!" *\n *     cc {file} -o {exe}\n"
    else
      s!" * A C program drives it through its descriptor, {pre}_program, with the\n" ++
      " * calls of rt/t1k.h (docs/vm.md, \"The host interface\").\n"
  out := out.push s!"/*
 * {file}: compiled by t1k from {entryList p}. Do not edit.
 *
 * Standalone C11: the T1K runtime is part of this file, all of it static
 * but the program's descriptor.
{use} *
 * Target: {tg.ptrBytes * 8}-bit pointers, a {tg.intBits}-bit std::int.
 */"
  out := out.push "#if defined __GNUC__\n\
    /* What of the runtime a program does not use is not worth a warning. */\n\
    #pragma GCC diagnostic ignored \"-Wunused-function\"\n#endif"
  -- The runtime's types, with what the collectors share (T1K_RUNTIME),
  -- and a program that allocates has both collectors: the portable one,
  -- and on Linux the concurrent one (unless T1K_NO_C4, which tests the
  -- other alone), which needs the C library's system interface.
  let allocates := [RO.new, .newk, .amake, .scat, .tostr].any p.used.contains
  -- What the runtime needs to know of the program, all of it here.
  let mut config := #[("T1K_RUNTIME", "1", "the runtime's own part of t1k.h"),
    ("T1K_INT_BITS", toString tg.intBits, "the width of std::int"),
    ("T1K_STRING_TYPE", toString (← w.typeIdx p.m.strType), "strings' type, in t1k_types")]
  if allocates then
    config := config.push ("T1K_ALLOCATES", "1", "it allocates: the collectors")
  if opts.cMain then
    config := config.push ("T1K_HOSTED", "1", "the hosted main")
  let cw := config.foldl (fun n (k, _, _) => Nat.max n k.length) 0
  let vw := config.foldl (fun n (_, v, _) => Nat.max n v.length) 0
  out := out.push ("/* What the runtime needs to know of the program (rt/vm.c). */\n" ++
    "\n".intercalate (config.toList.map fun (k, v, c) =>
      s!"#define {padTo k cw} {padTo v vw} /* {c} */") ++
    (if allocates then "\n/* The concurrent collector (rt/gc_c4.c), on Linux's interface, \
      unless T1K_NO_C4. */\n\
      #if defined __linux__ && !defined T1K_NO_C4\n\
      #ifndef _GNU_SOURCE\n#define _GNU_SOURCE 1\n#endif\n#define T1K_C4 1\n#endif" else ""))
  out := out.push (runtimeNote rt (if allocates
    then "The T1K runtime (rt/t1k.h, rt/gc_portable.c, rt/gc_c4.c, rt/vm.c)."
    else "The T1K runtime (rt/t1k.h, rt/vm.c)."))
  out := out.push rt.types
  if allocates then
    out := out.push rt.portable
    out := out.push rt.c4
  -- The program.
  out := out.push (heading "The program.")
  let opWidth := p.used.foldl (fun n o => Nat.max n o.name.length) 0
  out := out.push ("/* The opcodes the program uses, numbered for it (docs/vm.md). */\n" ++
    "\n".intercalate ((List.range p.used.size).map fun i =>
      s!"#define T1K_OP_{padTo p.used[i]!.name opWidth} {i}"))
  out := out.push s!"_Static_assert(sizeof(void *) == {tg.ptrBytes} && sizeof(t1k_array) == \
    {p.L.array.size},\n\t\"t1k: pointers are not {tg.ptrBytes} bytes (see t1k --target)\");"
  for t in ← w.structOrder do
    out := out.push (← w.structDef t)
  -- The bytecode.
  let num (o : RO) : Nat := (p.used.findIdx? (· == o)).getD 0
  let (listing, size, notes) ← w.codeListing num
  out := out.push s!"/* The code: each instruction's words, its offset and what it does. */\n\
    static const uint32_t t1k_code[{Nat.max 1 size}] = \{\n{listing}\n};"
  unless notes.isEmpty do
    out := out.push ("/* What the instructions that read references read, by offset: the VM\n" ++
      " * names it when there is nothing to read. */\n" ++
      s!"#define T1K_NOTES {notes.size}\n" ++
      s!"static const t1k_note t1k_notes[{notes.size}] = \{\n" ++
      String.join ((notes.qsort (·.1 < ·.1)).toList.map fun (pc, what) =>
        s!"\t\{ .pc = {pc}, .what = {cString what} },\n") ++ "};")
  unless p.origins.isEmpty do
    out := out.push ("/* Code inlined from other functions: where each run of it, or of the\n" ++
      " * code around it, starts, by offset, and whose code it is, which an error\n" ++
      " * names. */\n" ++
      s!"#define T1K_ORIGINS {p.origins.size}\n" ++
      s!"static const t1k_origin t1k_origins[{p.origins.size}] = \{\n" ++
      commented (p.origins.map fun (pc, f) =>
        (s!"\{ .pc = {pc}, .fn = {f} },", cComment ((p.fns[f]?.map (·.name)).getD ""))) ++ "};")
  -- The tables: instances to initialise, reference slots, super-types,
  -- then the functions and the type descriptors that point into them.
  let mut inits : Array String := #[]
  let mut spans : Array String := #[]
  let mut supers : Array String := #[]
  let ptr (table : String) (start count : Nat) : String :=
    if count == 0 then "NULL" else s!"&{table}[{start}]"
  let initText (off : Nat) (t : TypeId) (count stride : Nat) : Except String String := do
    let mut fs := [s!".off = {off}", s!".type = {← w.typeRef t}", s!".count = {count}"]
    if stride != 0 then fs := fs ++ [s!".stride = {stride}"]
    return "{ " ++ ", ".intercalate fs ++ " }"
  let spanText (off count stride : Nat) : String :=
    "{ " ++ s!".off = {off}, .count = {count}" ++
      (if stride != 0 then s!", .stride = {stride}" else "") ++ " }"
  let mut fnRows : Array (String × String) := #[]
  for i in [0:p.fns.size] do
    let f := p.fns[i]!
    let (t1, is) := intern inits (← f.inits.mapM fun ini => initText ini.off ini.ty ini.count ini.stride)
    inits := t1
    let (t2, ss) := intern spans (f.spans.map fun sp => spanText sp.off sp.count sp.stride)
    spans := t2
    let mut fs := [s!".code = {p.offsets[i]!}", s!".nr = {f.nr}"]
    if f.frameSize != 0 then fs := fs ++ [s!".frame = {f.frameSize}"]
    unless f.inits.isEmpty do
      fs := fs ++ [s!".ninits = {f.inits.size}", s!".inits = {ptr "t1k_inits" is f.inits.size}"]
    unless f.spans.isEmpty do
      fs := fs ++ [s!".nspans = {f.spans.size}", s!".spans = {ptr "t1k_spans" ss f.spans.size}"]
    fnRows := fnRows.push (s!"\{ {", ".intercalate fs} },", cComment f.name)
  let needSupers := p.used.contains .subtype
  let mut descRows : Array String := #[]
  for i in [0:p.types.size] do
    let t := p.types[i]!
    let mut fs := [s!".hdr = &t1k_types[0]", s!".index = {i}"]
    match (w.ts.get t).kind with
    | .array e emb =>
      fs := fs ++ [".kind = T1K_KIND_ARRAY", s!".size = {p.L.array.size}",
        s!".esize = {(← p.L.elementSize t).1}"]
      if emb then fs := fs ++ [".eflags = T1K_ELEM_INSTANCES", s!".elem = {← w.typeRef e}"]
      else if Sto.ofType e == .ref then fs := fs ++ [".eflags = T1K_ELEM_REFS"]
    | .arena _ => fs := fs ++ [".kind = T1K_KIND_ARENA", s!".size = {(← p.L.instanceSize t).1}"]
    | _ =>
      match p.L.struct? t with
      | some l =>
        fs := fs ++ [".kind = T1K_KIND_STRUCT", s!".size = {l.size}"]
        let emb ← p.L.embedded t
        let (t1, is) := intern inits (← emb.mapM fun (off, et, count, stride) =>
          initText off et count stride)
        inits := t1
        unless emb.isEmpty do
          fs := fs ++ [s!".ninits = {emb.size}", s!".inits = {ptr "t1k_inits" is emb.size}"]
        let elts := (w.ts.get t).elts
        let mut run : Array String := #[]
        for j in [0:elts.size] do
          match elts[j]!.kind with
          | .field ft => if Sto.ofType ft == .ref then run := run.push (spanText l.offsets[j]! 1 0)
          | .fields n ft =>
            if Sto.ofType ft == .ref then run := run.push (spanText l.offsets[j]! n tg.ptrBytes)
          | _ => pure ()
        let (t2, ss) := intern spans run
        spans := t2
        unless run.isEmpty do
          fs := fs ++ [s!".nspans = {run.size}", s!".spans = {ptr "t1k_spans" ss run.size}"]
      | none => fs := fs ++ [".kind = T1K_KIND_OTHER"]
    if needSupers then
      let mine := ((List.range p.types.size).filter fun j =>
        j != i && w.ts.isSubtype t p.types[j]!).map toString
      let (t3, us) := intern supers mine.toArray
      supers := t3
      unless mine.isEmpty do
        fs := fs ++ [s!".nsupers = {mine.length}", s!".supers = {ptr "t1k_supers" us mine.length}"]
    fs := fs ++ [s!".name = {cString (w.ts.name t)}"]
    descRows := descRows.push ((CInit.group (fs.map fun f => (none, .leaf f))).render 1 9)
  unless inits.isEmpty do
    out := out.push s!"static const t1k_type t1k_types[{p.types.size}];"
    out := out.push ("/* Instances to initialise: in frames, and embedded in others. */\n" ++
      s!"static const t1k_inst t1k_inits[{inits.size}] = \{\n" ++
      String.join (inits.toList.map ("\t" ++ · ++ ",\n")) ++ "};")
  unless spans.isEmpty do
    out := out.push ("/* Reference slots, which the collector follows: in frames, and in instances. */\n" ++
      s!"static const t1k_span t1k_spans[{spans.size}] = \{\n" ++
      String.join (spans.toList.map ("\t" ++ · ++ ",\n")) ++ "};")
  unless supers.isEmpty do
    out := out.push ("/* Super-types, for subtype?, by index in t1k_types. */\n" ++
      s!"static const uint32_t t1k_supers[{supers.size}] = " ++
      (CInit.group (supers.toList.map fun x => (none, .leaf x))).render 0 40 ++ ";")
  out := out.push ("/* The functions: where their code starts, their windows, their frames. */\n" ++
    s!"static const t1k_fn t1k_fns[{p.fns.size}] = \{\n" ++ commented fnRows ++ "};")
  out := out.push ("/* The types the program has instances or values of. */\n" ++
    s!"static const t1k_type t1k_types[{p.types.size}] = \{\n" ++
    String.join (descRows.toList.map ("\t" ++ · ++ ",\n")) ++ "};")
  -- Static objects.
  unless order.isEmpty do
    let mut defs := #["/* The objects the program was given when it was compiled, read-only. */"]
    for a in ahead do defs := defs.push ((← w.staticDef a).1 ++ ";")
    for a in order do
      let (decl, init) ← w.staticDef a
      defs := defs.push s!"{decl} = {init};"
    out := out.push ("\n".intercalate defs.toList)
  -- Constants.
  unless p.consts.isEmpty do
    let rows ← p.consts.toList.zipIdx.mapM fun ((c, i) : Const × Nat) => do
      let v ← match c with
        | .desc t => pure s!"(void *){← w.typeRef t}"
        | .obj a => pure s!"(void *)&{w.home a}"
      return (s!"{v},", cComment (w.constText i))
    out := out.push ("/* What CONST pushes. */\n" ++
      s!"static void *const t1k_consts[{p.consts.size}] = \{\n" ++ commented rows.toArray ++ "};")
  let entryRows := p.entries.map fun (name, f) => (s!"{f},", cComment name)
  out := out.push ("/* The functions of the entry points, by index (t1k_start). */\n" ++
    s!"#define T1K_ENTRIES {p.entries.size}\n" ++
    s!"static const uint32_t t1k_entries[{Nat.max 1 p.entries.size}] = \{\n" ++
    commented entryRows ++ "};")
  let externs := w.usedExterns
  unless externs.isEmpty do
    out := out.push "static int t1k_extern_call(t1k_vm *vm, uint32_t e, void **r, uint64_t *w);"
  -- The VM: a function per instruction the program uses, defined by the
  -- runtime, in a table by opcode, through which each calls the next.
  let opFn (o : RO) : String := s!"t1k_op_{o.name.toLower}"
  out := out.push ("/* The instructions the program uses: a function each (rt/vm.c), by opcode. */\n" ++
    String.join (p.used.toList.map fun o => s!"static t1k_op {opFn o};\n") ++
    s!"static t1k_op *const t1k_ops[{p.used.size}] = \{\n" ++
    String.join (p.used.toList.map fun o => s!"\t{opFn o},\n") ++ "};")
  out := out.push rt.vm
  -- The functions of the opcodes of the runtime's families it uses.
  let defs := p.used.toList.filterMap RO.family?
  unless defs.isEmpty do
    out := out.push ("/* The instructions the program uses of the runtime's families (rt/vm.c). */\n" ++
      "\n".intercalate defs)
  -- The host interface: the context, the externs, the descriptor.
  out := out.push (heading "The host interface.")
  out := out.push (w.ctxType pre)
  for d in ← w.hostDecls pre do
    out := out.push d
  unless externs.isEmpty do
    out := out.push (w.externCall pre)
  let names (title var : String) (xs : List String) : String :=
    s!"/* {title} */\nstatic const char *const {var}[{Nat.max 1 xs.length}] = \{\n" ++
    String.join (xs.map fun x => s!"\t{cString x},\n") ++ "};"
  out := out.push (names "The names of the entry points, by index." "t1k_entry_names"
    (p.entries.toList.map (·.1)))
  unless externs.isEmpty do
    out := out.push (names "The C names of the externs, in the order of the structure." "t1k_extern_names"
      (externs.map (·.2.cname)))
  out := out.push (names "The names of the functions, by index, for messages." "t1k_fn_names"
    (p.fns.toList.map (·.name)))
  out := out.push (s!"static int\nt1k_program_init(t1k_vm *vm, const t1k_config *config)\n\{\n" ++
    s!"\t{pre}_ctx *ctx = ({pre}_ctx *)(void *)vm;\n\n" ++
    s!"\treturn t1k_vm_init(vm, &{pre}_program, config, ctx->os, \
      (uint32_t)(sizeof ctx->os / sizeof *ctx->os), ctx->ws, ctx->rs, ctx->fs);\n}")
  let fields : List (String × String) := [
    ("abi", "T1K_ABI"), ("name", cString pre), ("ctx_size", s!"sizeof({pre}_ctx)"),
    ("nentries", toString p.entries.size), ("entries", "t1k_entry_names"),
    ("nexterns", toString externs.length),
    ("externs", if externs.isEmpty then "NULL" else "t1k_extern_names"),
    ("nfns", toString p.fns.size), ("fns", "t1k_fn_names"),
    ("allocates", if allocates then "1" else "0"),
    ("init", "t1k_program_init"), ("start", "t1k_vm_start"), ("run", "t1k_vm_run"),
    ("stats", "t1k_vm_stats"), ("fini", "t1k_vm_fini")]
  out := out.push (s!"const t1k_program {pre}_program = \{\n" ++
    String.join (fields.map fun (k, v) => s!"\t.{k} = {v},\n") ++ "};")
  if opts.cMain then
    out := out.push s!"int\nmain(void)\n\{\n\tstatic {pre}_ctx ctx;\n\n\
      \treturn t1k_hosted(&{pre}_program, &ctx.vm);\n}"
  return tidy ("\n\n".intercalate out.toList)

end T1k.Gen
