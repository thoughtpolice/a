-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Select

/-!
# Writing a compiled program as C

The C file a compiled program becomes (`docs/design.md`, section 6.3), in
order:

1. the first inclusion of `t1k.h`, the configuration and opcode macros;
2. a C structure per structure type, with static assertions that the C
   compiler lays it out as `T1k.Gen.Layout` did for the target;
3. the bytecode, the function table, the instances to initialise, the type
   descriptors;
4. the static objects, declared first and then defined, since they may
   refer to each other, and the constants;
5. the second inclusion (the VM loop), the context type and the host
   interface, named after a prefix:

```c
typedef struct { t1k_vm vm; ... } prog_ctx;
void prog_start_main(prog_ctx *ctx);
int prog_run(prog_ctx *ctx);
```

With `cMain` set, the file also gets a C `main` that runs the first entry
point with standard output as its output port.
-/

namespace T1k.Gen

/-- What the host interface is called, whether to add a C `main`, and the
header that declares the interface, if one is written. -/
structure EmitOptions where
  cPrefix : String := "prog"
  cMain : Bool := false
  header : Option String := none
  /-- The heap of the C `main`, in bytes, for a program that allocates. -/
  heapSize : Nat := 1048576
  deriving Inhabited

/-- A C identifier from a T1K name: letters, digits and underscores kept,
the rest replaced, and the namespace dropped. -/
def cIdent (s : String) : String :=
  let raw := (s.splitOn "::").getLast!
  String.ofList (raw.toList.map fun c => if c.isAlphanum || c == '_' then c else '_')

/-- A C string literal. -/
def cString (s : String) : String :=
  let body := s.toList.foldl (fun acc c =>
    if c == '"' || c == '\\' then acc ++ "\\" ++ c.toString
    else if c.toNat < 32 || c.toNat > 126 then acc ++ s!"\\{String.ofList (Nat.toDigits 8 c.toNat)}"
    else acc.push c) ""
  "\"" ++ body ++ "\""

/-- Items, comma-separated, a few per line. -/
def cList (xs : List String) (perLine : Nat := 12) : String :=
  let rows := (List.range ((xs.length + perLine - 1) / perLine)).map fun r =>
    "\t" ++ ", ".intercalate ((xs.drop (r * perLine)).take perLine)
  ",\n".intercalate rows

/-- Writing a program: its tables and layouts at hand. -/
structure Writer where
  p : Program
  tg : Target
  L : Layouts
  ts : Types

namespace Writer

def typeIdx (w : Writer) (t : TypeId) : Except String Nat :=
  match w.p.types.findIdx? (· == t) with
  | some i => .ok i
  | none => .error s!"type {w.ts.name t} has no descriptor"

/-- The C type of an instance of a structure or array type. -/
def instType (w : Writer) (t : TypeId) : Except String String := do
  if w.ts.isArray t then return "t1k_array"
  return s!"struct t1s_{← w.typeIdx t}"

/-- The C declaration of element `j` of a structure. -/
def member (w : Writer) (j : Nat) : EltKind → Except String String
  | .field ft => return s!"{cType w.tg (Sto.ofType ft)} m{j};"
  | .fields n ft => return s!"{cType w.tg (Sto.ofType ft)} m{j}[{n}];"
  | .embed et _ => return s!"{← w.instType et} m{j};"
  | .embeds n et => return s!"{← w.instType et} m{j}[{n}];"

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

/-- The C structure of a type and the assertion that C lays it out as we do. -/
def structDef (w : Writer) (t : TypeId) : Except String String := do
  let i ← w.typeIdx t
  let l ← w.L.struct t
  let elts := (w.ts.get t).elts
  let mut lines := #[s!"struct t1s_{i} \{\t/* {w.ts.name t} */", "\tconst t1k_type *hdr;"]
  let mut checks := #[s!"sizeof(struct t1s_{i}) == {l.size}"]
  for j in [0:elts.size] do
    lines := lines.push ("\t" ++ (← w.member j elts[j]!.kind))
    checks := checks.push s!"offsetof(struct t1s_{i}, m{j}) == {l.offsets[j]!}"
  lines := lines.push "};"
  lines := lines.push s!"_Static_assert({" && ".intercalate checks.toList},
\t\"t1k: the C layout of {w.ts.name t} is not the target's (see t1k --target)\");"
  return "\n".intercalate lines.toList

/-- A slot of class `s` holding `x`, as a C initializer. -/
def slotInit (w : Writer) (s : Sto) (x : Slot) : Except String String := do
  match x with
  | none => return "0"
  | some v =>
    match v, s with
    | .ref r, .ref => return s!"(void *)&{w.p.image.home r |>.c}"
    | .type t, .ref => return s!"(void *)&t1k_types[{← w.typeIdx t}]"
    | v, s =>
      match valueNum v with
      | some n => if s != .ref then return cNum w.tg s n else throw "integer in a reference slot"
      | none => throw "reference in an integer slot"

/-- The C initializer of a static structure or array instance; `fuel`
bounds the embedding depth. -/
def instInit (w : Writer) : Nat → Addr → Except String String
  | 0, _ => throw "static data nested too deep"
  | fuel + 1, a => do
    let h := w.p.m.heap
    match ← h.get a with
    | .array t view =>
      let data := match view with
        | some v => s!"(void *)&{(w.p.image.home v.chunk).c}[{v.off}], {v.len}"
        | none => "0, 0"
      return s!"\{&t1k_types[{← w.typeIdx t}], {data}}"
    | .struct t fields embeds arrays =>
      let elts := (w.ts.get t).elts
      let mut parts := #[s!"&t1k_types[{← w.typeIdx t}]"]
      for e in elts do
        match e.kind with
        | .field ft => parts := parts.push (← w.slotInit (Sto.ofType ft) fields[e.off]!)
        | .embed _ _ => parts := parts.push (← instInit w fuel embeds[e.off]!)
        | .fields _ ft =>
          let xs ← (← h.chunkSlots arrays[e.off]!).toList.mapM (w.slotInit (Sto.ofType ft))
          parts := parts.push ("{" ++ ", ".intercalate xs ++ "}")
        | .embeds _ _ =>
          let xs ← (← h.chunkSlots arrays[e.off]!).toList.mapM fun
            | some (.ref x) => instInit w fuel x
            | _ => throw "embedded array of instances without its instances"
          parts := parts.push ("{" ++ ", ".intercalate xs ++ "}")
      return "{" ++ ", ".intercalate parts.toList ++ "}"
    | .chunk _ => throw "storage is not an instance"

/-- The declaration (without initializer) and the initializer of a static
object defined at the top level; `none` for the others. -/
def staticDef (w : Writer) (a : Addr) : Except String (Option (String × String)) := do
  let img := w.p.image
  unless img.isTop a do return none
  let h := w.p.m.heap
  let fuel := h.objs.size + 1
  match ← h.get a with
  | .struct t .. => return some (s!"static const {← w.instType t} t1o_{a}", ← w.instInit fuel a)
  | .array t _ => return some (s!"static const {← w.instType t} t1o_{a}", ← w.instInit fuel a)
  | .chunk slots =>
    let some (e, emb) := img.chunks[a]? | return none
    if emb then
      let xs ← slots.toList.mapM fun
        | some (.ref x) => w.instInit fuel x
        | _ => throw "array of instances without its instances"
      return some (s!"static const {← w.instType e} t1c_{a}[{slots.size}]",
                   "{\n" ++ cList xs 1 ++ "\n}")
    else
      let xs ← slots.toList.mapM (w.slotInit (Sto.ofType e))
      return some (s!"static const {cType w.tg (Sto.ofType e)} t1c_{a}[{slots.size}]",
                   "{\n" ++ cList xs ++ "\n}")

/-- The C prototype of an extern: the host's user pointer, the parameters,
then pointers for the results when there are several. -/
def externProto (w : Writer) (e : Extern) : String :=
  let cty (t : TypeId) := cType w.tg (Sto.ofType t)
  let params := e.params.toList.zipIdx.map fun ((t, j) : TypeId × Nat) => s!"{cty t} a{j}"
  let (ret, outs) := match e.results.toList with
    | [] => ("void", [])
    | [r] => (cty r, [])
    | rs => ("void", rs.zipIdx.map fun ((r, j) : TypeId × Nat) => s!"{cty r} *r{j}")
  s!"{ret} {e.cname}({", ".intercalate ("void *user" :: params ++ outs)})"

/-- The externs the program calls, by index. -/
def usedExterns (w : Writer) : List (Nat × Extern) :=
  let used := w.p.fns.toList.flatMap fun f => f.code.toList.filterMap fun
    | .op .extern [i] => some i
    | _ => none
  (List.range w.p.m.externs.size).filterMap fun i =>
    if used.contains i then w.p.m.externs[i]?.map (i, ·) else none

/-- The function the VM's `EXTERN` calls: each extern's arguments popped
into C variables, the call, the results pushed. -/
def externCall (w : Writer) : String := Id.run do
  let mut lines := #["static void", "t1k_extern_call(t1k_vm *vm, uint32_t e)", "{",
    "\tswitch (e) {"]
  for (i, e) in w.usedExterns do
    lines := lines.push s!"\tcase {i}: \{\t/* {e.name} */"
    for j in [0:e.params.size] do
      lines := lines.push s!"\t\t{cType w.tg (Sto.ofType e.params[j]!)} a{j};"
    for j in [0:e.results.size] do
      lines := lines.push s!"\t\t{cType w.tg (Sto.ofType e.results[j]!)} r{j};"
    lines := lines.push ""
    for j' in [0:e.params.size] do
      let j := e.params.size - 1 - j'
      let s := Sto.ofType e.params[j]!
      if s == .ref then lines := lines.push s!"\t\ta{j} = vm->os[--vm->osp];"
      else lines := lines.push s!"\t\ta{j} = ({cType w.tg s})t1k_popv(vm, {s.code});"
    let args := "vm->user" :: (List.range e.params.size).map (s!"a{·}")
    let outs := if e.results.size ≥ 2 then (List.range e.results.size).map (s!"&r{·}") else []
    let call := s!"{e.cname}({", ".intercalate (args ++ outs)});"
    lines := lines.push (if e.results.size == 1 then s!"\t\tr0 = {call}" else s!"\t\t{call}")
    for j in [0:e.results.size] do
      lines := lines.push s!"\t\tt1k_pushv(vm, {(Sto.ofType e.results[j]!).code}, r{j});"
    lines := lines.push "\t\tbreak;"
    lines := lines.push "\t}"
  lines := lines ++ #["\t}", "}"]
  return "\n".intercalate lines.toList

/-- The context type, with the bounds the analysis found. -/
def ctxType (w : Writer) (pre : String) : String :=
  let b := w.p.bounds
  let cell := 8
  s!"/* The context: stacks of {b.os} references, {b.ws} words, {b.rs} calls, \
    {b.fs} bytes of frames. */
typedef struct \{
\tt1k_vm vm;
\tvoid *os[{b.os + 1}];
\tuint32_t ws[{b.ws + 1}];
\tt1k_ret rs[{b.rs + 1}];
\tt1k_cell fs[{(b.fs + cell - 1) / cell + 1}];
} {pre}_ctx;"

/-- The prototypes of the host interface and of the externs. -/
def protos (w : Writer) (pre : String) : List String :=
  w.p.entries.toList.map (fun (name, _) => s!"void {pre}_start_{cIdent name}({pre}_ctx *ctx);") ++
  [s!"int {pre}_run({pre}_ctx *ctx);"] ++
  w.usedExterns.map fun (_, e) => s!"{w.externProto e};"

end Writer

/-- The header of a compiled program, for a host in another C file. -/
def emitHeader (p : Program) (opts : EmitOptions) : String :=
  let w : Writer := { p, tg := p.m.target, L := p.L, ts := p.m.types }
  let pre := opts.cPrefix
  let guard := (cIdent pre).toUpper ++ "_H"
  "\n".intercalate ([
    s!"/* Generated by t1k: the host interface of {pre}. Do not edit. */\n",
    s!"#ifndef {guard}", s!"#define {guard}\n", "#include \"t1k.h\"\n",
    w.ctxType pre, ""] ++ w.protos pre ++ ["", s!"#endif /* {guard} */"]) ++ "\n"

def emit (p : Program) (opts : EmitOptions) : Except String String := do
  let tg := p.m.target
  let w : Writer := { p, tg, L := p.L, ts := p.m.types }
  let pre := opts.cPrefix
  let mut out : Array String := #[]
  let entryNames := ", ".intercalate (p.entries.toList.map (·.1))
  out := out.push s!"/* Generated by t1k from the entry points {entryNames}. Do not edit. */\n"
  out := out.push "#include \"t1k.h\""
  if let some h := opts.header then out := out.push s!"#include \"{h}\""
  out := out.push ""
  out := out.push s!"#define T1K_INT_BITS {tg.intBits}"
  out := out.push s!"#define T1K_STRING_TYPE {← w.typeIdx p.m.strType}"
  if opts.cMain then
    out := out.push "#define T1K_HOSTED 1"
    if [Opc.new, .amake, .scat, .tostr, .tname].any p.used.contains then
      out := out.push s!"#define T1K_HOSTED_HEAP {opts.heapSize}"
  for i in [0:p.used.size] do
    out := out.push s!"#define T1K_OP_{p.used[i]!.name} {i}"
  out := out.push s!"\n_Static_assert(sizeof(void *) == {tg.ptrBytes} && sizeof(t1k_array) == \
    {p.L.array.size},\n\t\"t1k: pointers are not {tg.ptrBytes} bytes (see t1k --target)\");"
  -- Structures.
  for t in ← w.structOrder do
    out := out.push ("\n" ++ (← w.structDef t))
  -- The bytecode.
  let bytes := p.code.data.toList.map toString
  out := out.push s!"\nstatic const uint8_t t1k_code[{Nat.max 1 bytes.length}] = \{"
  out := out.push (if bytes.isEmpty then "\t0" else cList bytes 16)
  out := out.push "};"
  -- The tables that function entries and descriptors point into: the
  -- instances to initialise, the reference slots, the super-types.
  let mut inits : Array String := #[]
  let mut spans : Array String := #[]
  let mut supers : Array String := #[]
  let ptr (table : String) (start count : Nat) : String :=
    if count == 0 then "0" else s!"&{table}[{start}]"
  let mut fnRows : Array String := #[]
  for i in [0:p.fns.size] do
    let f := p.fns[i]!
    let (is, ss) := (inits.size, spans.size)
    for ini in f.inits do
      inits := inits.push s!"\{{ini.off}, &t1k_types[{← w.typeIdx ini.ty}], {ini.count}, {ini.stride}}"
    for sp in f.spans do
      spans := spans.push s!"\{{sp.off}, {sp.count}, {sp.stride}}"
    fnRows := fnRows.push (s!"\t\{{p.offsets[i]!}, {f.frameSize}, {f.inits.size}, " ++
      s!"{ptr "t1k_inits" is f.inits.size}, {f.spans.size}, {ptr "t1k_spans" ss f.spans.size}}, " ++
      s!"/* {f.name} */")
  -- Descriptors; for subtype?, each lists its strict super-types in the
  -- table, which holds every type a type value may denote.
  let needSupers := p.used.contains .subtype
  let mut descRows : Array String := #[]
  for i in [0:p.types.size] do
    let t := p.types[i]!
    let (is, ss, us) := (inits.size, spans.size, supers.size)
    let mut kind := 2
    let mut size := 0
    let mut nInits := 0
    let mut nSpans := 0
    let mut elem := "0"
    let mut esize := 0
    let mut eflags := 0
    match (w.ts.get t).kind with
    | .array e emb =>
      kind := 1
      size := p.L.array.size
      esize := (← p.L.elementSize t).1
      if emb then
        eflags := 2
        elem := s!"&t1k_types[{← w.typeIdx e}]"
      else if Sto.ofType e == .ref then eflags := 1
    | _ =>
      if let some l := p.L.struct? t then
        kind := 0
        size := l.size
        let emb ← p.L.embedded t
        nInits := emb.size
        for (off, et, count, stride) in emb do
          inits := inits.push s!"\{{off}, &t1k_types[{← w.typeIdx et}], {count}, {stride}}"
        let elts := (w.ts.get t).elts
        for j in [0:elts.size] do
          match elts[j]!.kind with
          | .field ft =>
            if Sto.ofType ft == .ref then
              spans := spans.push s!"\{{l.offsets[j]!}, 1, 0}"
              nSpans := nSpans + 1
          | .fields n ft =>
            if Sto.ofType ft == .ref then
              spans := spans.push s!"\{{l.offsets[j]!}, {n}, {tg.ptrBytes}}"
              nSpans := nSpans + 1
          | _ => pure ()
    if needSupers then
      for j in [0:p.types.size] do
        if j != i && w.ts.isSubtype t p.types[j]! then supers := supers.push (toString j)
    let nSupers := supers.size - us
    descRows := descRows.push (s!"\t\{&t1k_types[0], {i}, {kind}, {size}, " ++
      s!"{nInits}, {ptr "t1k_inits" is nInits}, {nSpans}, {ptr "t1k_spans" ss nSpans}, " ++
      s!"{nSupers}, {ptr "t1k_supers" us nSupers}, {elem}, {esize}, {eflags}, " ++
      s!"{cString (w.ts.name t)}},")
  out := out.push s!"\nstatic const t1k_type t1k_types[{p.types.size}];"
  out := out.push "\nstatic const t1k_init t1k_inits[] = {"
  out := out.push (if inits.isEmpty then "\t{0, 0, 0, 0}" else cList inits.toList 2)
  out := out.push "};"
  out := out.push "\nstatic const t1k_span t1k_spans[] = {"
  out := out.push (if spans.isEmpty then "\t{0, 0, 0}" else cList spans.toList 4)
  out := out.push "};"
  out := out.push "\nstatic const uint32_t t1k_supers[] = {"
  out := out.push (if supers.isEmpty then "\t0" else cList supers.toList 16)
  out := out.push "};"
  out := out.push "\nstatic const t1k_fn t1k_fns[] = {"
  out := out ++ fnRows
  out := out.push "};"
  out := out.push s!"\nstatic const t1k_type t1k_types[{p.types.size}] = \{"
  out := out ++ descRows
  out := out.push "};"
  -- Static objects.
  let mut defs : Array (String × String) := #[]
  for a in p.image.objs do
    if let some d ← w.staticDef a then defs := defs.push d
  unless defs.isEmpty do
    out := out.push ""
    for (decl, _) in defs do out := out.push (decl ++ ";")
    for (decl, init) in defs do out := out.push s!"{decl} = {init};"
  -- Constants.
  let mut consts : Array String := #[]
  for c in p.consts do
    match c with
    | .desc t => consts := consts.push s!"(void *)&t1k_types[{← w.typeIdx t}]"
    | .obj a => consts := consts.push s!"(void *)&{(p.image.home a).c}"
  out := out.push "\nstatic void *const t1k_consts[] = {"
  out := out.push (if consts.isEmpty then "\t0" else cList consts.toList 2)
  out := out.push "};"
  let externs := w.usedExterns
  unless externs.isEmpty do
    out := out.push "\nstatic void t1k_extern_call(t1k_vm *vm, uint32_t e);"
  out := out.push "\n#define T1K_IMPLEMENTATION\n#include \"t1k.h\"\n"
  if opts.header.isNone then out := out.push (w.ctxType pre)
  unless externs.isEmpty do
    out := out.push ""
    for (_, e) in externs do out := out.push s!"{w.externProto e};"
    out := out.push ("\n" ++ w.externCall)
  for (name, f) in p.entries do
    out := out.push s!"
void
{pre}_start_{cIdent name}({pre}_ctx *ctx)
\{
\tt1k_start(&ctx->vm, ctx->os, ctx->ws, ctx->rs, ctx->fs, {f});
}"
  out := out.push s!"
int
{pre}_run({pre}_ctx *ctx)
\{
\treturn t1k_run(&ctx->vm);
}"
  if opts.cMain then
    let some (name, _) := p.entries[0]? | throw "no entry point"
    out := out.push s!"
int
main(void)
\{
\tstatic {pre}_ctx ctx;

\t{pre}_start_{cIdent name}(&ctx);
\treturn t1k_hosted(&ctx.vm);
}"
  return "\n".intercalate out.toList ++ "\n"

end T1k.Gen
