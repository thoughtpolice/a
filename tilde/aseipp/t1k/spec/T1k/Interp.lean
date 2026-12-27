-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Literal
import T1k.Machine

/-!
# The interpreter

The interpreter loop of the specification, and the transition function of
the machine.

The loop is a primitive, `interpStep level stop`, run by a frame whose code
is that primitive followed by a jump back to it. Each step either runs the
code accumulated by the current builder, if it is automatic, complete and
non-empty, or reads one token and acts on it:

1. a constant (number, boolean, character, literal string) is compiled as a
   `const`;
2. a local accessor of the current builder (or of the automatic builders
   it inherits locals from) is compiled as its opcode;
3. otherwise the name is qualified (aliases, then the current namespace);
   an immediate function of that name runs, and anything else compiles to
   a `call`.

Function bodies go on a stack of builders driven by this one loop: `:`
pushes one, `;` pops it and registers the function. A nested loop, with its
own automatic builder and its own data stack, runs for `( ... )` and for
the parameter list of `:`, and stops at its `stop` token, after which a
continuation frame picks up its stack. Running an immediate function, or
the code an automatic builder has accumulated, pushes its frame above the
loop's.

Ported from `Interpreter.cs` of the T1 bootstrap (© 2019 Thomas Pornin,
MIT; see `LICENSE-T1.md`), where the loop and its continuations were C#
closures run by the CPU. Here they are `Prim` constructors.
-/

namespace T1k

namespace M

/-! ## Builders -/

def builders : M (Array Builder) := do return (← get).interp.builders

def setBuilders (bs : Array Builder) : M Unit :=
  modify fun m => { m with interp := { m.interp with builders := bs } }

def cur : M Builder := do
  match (← builders).back? with
  | some b => return b
  | none => fail "no function is being built"

def setCur (b : Builder) : M Unit := do
  let bs ← builders
  setBuilders (bs.pop.push b)

/-- The builders, and the interpreter state without them. Out of line, as
`Machine.takeHeap`. -/
@[noinline] private def takeBuilders (i : Interp) : Array Builder × Interp :=
  (i.builders, { i with builders := #[] })

@[noinline] private def popLast (bs : Array Builder) : Builder × Array Builder :=
  (bs.back!, bs.pop)

/-- Updates the current builder in place: `f` gets the only reference to it,
where reading it with `cur` would leave the builder stack's, and make
appending each opcode a copy of the code so far. -/
def onCur (f : Builder → Except String Builder) : M Unit := do
  let (bs, i) := takeBuilders (← modifyGet Machine.takeInterp)
  let put (bs : Array Builder) : M Unit := modify fun m => { m with interp := { i with builders := bs } }
  if bs.isEmpty then
    put bs
    fail "no function is being built"
  let (b, bs) := popLast bs
  match f b with
  | .ok b => put (bs.push b)
  | .error e => put bs; fail e

def append (op : Op) : M Unit := onCur fun b => .ok (b.append op)

def pushBuilder (b : Builder) : M Unit := do setBuilders ((← builders).push b)

def popBuilder : M Builder := do
  let b ← cur
  setBuilders (← builders).pop
  return b

/-- The index of the innermost automatic builder. -/
def innermostAuto : M (Option Nat) := do
  let bs ← builders
  return (List.range bs.size).reverse.find? fun i => bs[i]!.auto

/-! ## Tokens and names -/

def interp : M Interp := do return (← get).interp

def setInterp (i : Interp) : M Unit := modify fun m => { m with interp := i }

/-- The next token, or `none` at the end of the source. -/
def nextToken? : M (Option Token) := do
  let i ← interp
  match i.pushback with
  | t :: rest => setInterp { i with pushback := rest }; return some t
  | [] =>
    match i.sources with
    | [] => return none
    | l :: rest =>
      match l.next with
      | .error e => setInterp { i with pos := e.pos }; fail e.msg
      | .ok (none, l') => setInterp { i with sources := l' :: rest }; return none
      | .ok (some (t, p), l') =>
        setInterp { i with sources := l' :: rest, pos := p }
        return some t

def nextToken : M Token := do
  match ← nextToken? with
  | some t => return t
  | none => fail "unexpected end of source"

def pushbackToken (t : Token) : M Unit := do
  let i ← interp
  setInterp { i with pushback := t :: i.pushback }

/-- The name a token stands for in a name position: a word or punctuation as
itself, a literal string's contents. Constants are errors. -/
def tokenName (t : Token) : M (String × Bool) := do
  match t with
  | .str b =>
    match String.fromUTF8? b with
    | some s => return (s, true)
    | none => fail "name is not valid UTF-8"
  | .char _ => fail "expected a name, got a character constant"
  | .punct c => return (c.toString, false)
  | .word w =>
    if Literal.isConstant w then fail s!"expected a name, got the constant {w}"
    return (w, false)

/-- Qualifies a raw name: its alias if it has one, else the current
namespace. -/
def completeName (n : String) : M String := do
  if Name.isQualified n then return n
  let i ← interp
  match i.aliases[n]? with
  | some { dest := some d, .. } => return d
  | some { dest := none, .. } =>
    fail s!"name {n} is ambiguous: it is imported from several namespaces"
  | none => return Name.qualify i.ns n

/-- Parses a name: a literal string gives its contents verbatim, a word is
qualified. -/
def parseName : M String := do
  let (n, literal) ← tokenName (← nextToken)
  if literal then return n else completeName n

/-- Defines an alias explicitly (`alias`). -/
def addAlias (raw dest : String) : M Unit := do
  let i ← interp
  match i.aliases[raw]? with
  | some { dest := d, explicit := true } =>
    if d != some dest then fail s!"alias conflict for {raw}: {d.getD "?"} and {dest}"
  | _ => setInterp { i with aliases := i.aliases.insert raw { dest := some dest, explicit := true } }

/-- Adds the current export list of a namespace to the aliases. -/
def importNamespace (ns : String) : M Unit := do
  let some el := (← get).exports[ns]? | fail s!"no export list for namespace {ns}"
  let i ← interp
  unless i.imports.contains ns do setInterp { i with imports := i.imports.push ns }
  for q in el do importAlias q

def setNamespace (ns : String) : M Unit := do
  if Name.isQualified ns then fail s!"not a namespace: {ns}"
  let i ← interp
  setInterp { i with ns, aliases := {}, imports := #[] }
  if (← get).exports.contains "std" then importNamespace "std"

/-! ## Locals -/

/-- The accessor of a local name in the current builder or the automatic
builders it inherits from. -/
def lookupLocal (n : String) : M (Option Op) := do
  let bs ← builders
  let rec go (fuel : Nat) (i : Option Nat) : Option Op :=
    match fuel, i with
    | fuel + 1, some i =>
      let b := bs[i]!
      match b.local? n with
      | some op => some op
      | none => go fuel b.parent
    | _, _ => none
  return go bs.size (if bs.isEmpty then none else some (bs.size - 1))

/-- Warns when the accessors of a local hide those of a structure: with a
local `km`, `->km` sets the local, not the field, which is T1's rule and an
easy mistake. Structures name their accessors when their elements are
added, before they close and register them. -/
def warnHidden (loc : String) (names : List String) : M Unit := do
  let ts := (← get).types
  let mut hidden : List String := []
  let mut owner : Option TypeId := none
  for n in names do
    let some full ← tryCatch (some <$> completeName n) (fun _ => pure none) | continue
    let hides (e : Elt) : Bool :=
      e.kind.decorations.any fun (pre, suf) => e.accessor pre suf == full
    if let some i := ts.infos.findIdx? fun i => i.kind == .struct && i.elts.any hides then
      hidden := hidden ++ [full]
      owner := owner.orElse fun _ => some i
  if let some t := owner then
    let what := if hidden.length == 1 then "the accessor" else "the accessors"
    warn s!"the local {loc} hides {what} {" and ".intercalate hidden} of {ts.name t}"

/-- The jump of a control-flow native's kind: 0 always, 1 if true, 2 if
false (`cs-forward`, `cs-backward`). -/
def jumpKind (k : Int) (t : Nat) : M Op :=
  match k with
  | 0 => pure (.jump t)
  | 1 => pure (.jumpIf t)
  | 2 => pure (.jumpIfNot t)
  | _ => fail s!"invalid jump kind {k}"

/-- Whether the current builder declares a local of these accessors already,
as `same` says, in which case declaring it again reuses it: two counted
loops in a function may count with the same name. -/
def redeclared (names : List String) (same : List Op → Bool) : M Bool := do
  let b ← cur
  match names.mapM b.local? with
  | some ops => return same ops
  | none => return false

def addLocal (n : String) (op : Op) : M Unit := do
  if (← lookupLocal n).isSome then fail s!"local name collision on {n}"
  let b ← cur
  setCur { b with locals := b.locals.push (n, op) }

def defineLocal (n : String) (ty : TypeId) : M Unit := do
  if ← redeclared [n, "->" ++ n] (fun
      | [_, .putLocal _ t] | [_, .prim (.slotPut _ t)] => t == ty
      | _ => false) then return
  warnHidden n [n, "->" ++ n]
  let b ← cur
  if b.auto then
    let c ← alloc (.chunk #[Slot.init ty])
    addLocal n (.prim (.slotGet c n))
    addLocal ("->" ++ n) (.prim (.slotPut c ty))
  else
    let i := b.localTypes.size
    setCur { b with localTypes := b.localTypes.push ty }
    addLocal n (.getLocal i)
    addLocal ("->" ++ n) (.putLocal i ty)

def defineLocalArray (n : String) (len : Int) (ty : TypeId) : M Unit := do
  if len ≤ 0 then fail s!"invalid local array length {len}"
  let arrays := (← cur).arrays
  if ← redeclared [n ++ "@"] (fun
      | [.getLocalIdx a] => arrays[a]? == some { name := n, len := len.toNat, elem := ty, embedded := false }
      | _ => false) then return
  warnHidden n [n ++ "@", "->" ++ n ++ "@", n ++ "*"]
  let aty ← arrayType ty false
  let b ← cur
  if b.auto then
    let c ← alloc (Heap.newChunk ty len.toNat)
    addLocal (n ++ "@") (.prim (.chunkGet c n))
    addLocal ("->" ++ n ++ "@") (.prim (.chunkPut c ty))
    addLocal (n ++ "*") (.prim (.chunkView c aty))
  else
    let a := b.arrays.size
    setCur { b with arrays := b.arrays.push { name := n, len := len.toNat, elem := ty, embedded := false } }
    addLocal (n ++ "@") (.getLocalIdx a)
    addLocal ("->" ++ n ++ "@") (.putLocalIdx a ty)
    addLocal (n ++ "*") (.viewLocal a aty)

def defineLocalEmbed (n : String) (ty : TypeId) : M Unit := do
  let embeds := (← cur).embedTypes
  if ← redeclared [n ++ "&"] (fun
      | [.refLocal i] => embeds[i]? == some ty
      | _ => false) then return
  let ts := (← get).types
  unless ts.isEmbeddable ty || ts.isArena ty do fail s!"cannot embed type {← typeName ty}"
  warnHidden n [n ++ "&"]
  let b ← cur
  if b.auto then
    let a ← instantiate ty
    addLocal (n ++ "&") (.const (.ref a false))
  else
    let i := b.embedTypes.size
    setCur { b with embedTypes := b.embedTypes.push ty }
    addLocal (n ++ "&") (.refLocal i)

def defineLocalEmbedArray (n : String) (len : Int) (ty : TypeId) : M Unit := do
  if len ≤ 0 then fail s!"invalid local array length {len}"
  let arrays := (← cur).arrays
  if ← redeclared [n ++ "@&"] (fun
      | [.refLocalIdx a] => arrays[a]? == some { name := n, len := len.toNat, elem := ty, embedded := true }
      | _ => false) then return
  unless (← get).types.isEmbeddable ty do fail s!"cannot embed type {← typeName ty}"
  warnHidden n [n ++ "@&", n ++ "*"]
  let aty ← arrayType ty true
  let b ← cur
  if b.auto then
    let mut refs : Array Slot := #[]
    for _ in [0:len.toNat] do refs := refs.push (some (.ref (← instantiate ty) false))
    let c ← alloc (.chunk refs)
    addLocal (n ++ "@&") (.prim (.chunkGet c n))
    addLocal (n ++ "*") (.prim (.chunkView c aty))
  else
    let a := b.arrays.size
    setCur { b with arrays := b.arrays.push { name := n, len := len.toNat, elem := ty, embedded := true } }
    addLocal (n ++ "@&") (.refLocalIdx a)
    addLocal (n ++ "*") (.viewLocal a aty)

/-! ## Nested interpreters and function definitions -/

def loopFrame (level : Nat) (stop : Option String) : Frame :=
  { name := "<interpreter>", ops := #[.prim (.interpStep level stop), .jump 0] }

/-- Starts a nested interpreter stopping at `stop`, with a private stack;
`after` runs once it stops. -/
def startNested (stop : String) (after : Prim) : M Unit := do
  pushMark
  let parent ← innermostAuto
  pushBuilder { auto := true, name := "<automatic>", parent }
  let level := (← builders).size - 1
  pushFrame { name := "<continuation>", ops := #[.prim after, .ret] }
  pushFrame (loopFrame level (some stop))

/-- The qualifiers of a function header, up to the `(` of its parameter
list: whether it is immediate and whether it is exported. Repeating a
qualifier is allowed, so the count is bounded only to keep this structural. -/
def qualifiers : Nat → Bool → Bool → M (Bool × Bool)
  | 0, _, _ => fail "too many qualifiers in function header"
  | fuel + 1, imm, exp => do
    match ← nextToken with
    | .word "<immediate>" => qualifiers fuel true exp
    | .word "<export>" => qualifiers fuel imm true
    | .punct '(' => return (imm, exp)
    | t => fail s!"unexpected token in function header: {t.describe}"

/-- `:` — parses the name and qualifiers, then the parameter list. -/
def colon : M Unit := do
  let name ← parseName
  let (immediate, exported) ← qualifiers 16 false false
  startNested ")" (.startFunction name immediate exported)

/-- After the parameter list of `:`: starts the body's builder. -/
def startFunction (name : String) (immediate exported : Bool) : M Unit := do
  let vs ← popMark
  let params ← vs.mapM fun
    | .type t => pure t
    | _ => fail s!"parameter list of {name} holds a value that is not a type"
  if immediate && !params.isEmpty then
    fail s!"immediate function {name} cannot have parameters"
  pushBuilder { auto := false, name, header := some { name, params, immediate, exported } }

/-- `;` — finishes the current function and registers it. -/
def semicolon : M Unit := do
  let b ← cur
  let some h := b.header | fail "; outside a function definition"
  let code ← liftE b.finish
  discard popBuilder
  discard <| register h.name (if h.immediate then #[] else h.params) (.code code) h.immediate
  if h.exported then exportName h.name

/-! ## One step of the interpreter loop -/

def interpStep (level : Nat) (stop : Option String) : M Unit := do
  let b ← cur
  if b.auto then
    if let some (code, b') := b.takeAuto then
      setCur b'
      enterCode code
      return
  let done (what : String) : M Unit := do
    let bs ← builders
    unless bs.size == level + 1 && (← cur).auto && (← cur).isEmpty do
      fail s!"unfinished definition or control structure at {what}"
  match ← nextToken? with
  | none =>
    if let some s := stop then fail s!"unexpected end of source, expected {s}"
    done "end of source"
    popFrame
  | some t =>
    let text? : Option String := match t with
      | .word w => some w
      | .punct c => some c.toString
      | _ => none
    if stop.isSome && text? == stop then
      done (stop.getD "")
      discard popBuilder
      popFrame
      return
    match t with
    | .str bytes => append (.const (← newString bytes))
    | .char c => append (.const (Value.ofInt .u8 c.toNat))
    | .word w =>
      match Literal.ofWord? (← get).target w with
      | some (.ok v) => append (.const v)
      | some (.error e) => fail e
      | none => interpretWord w
    | .punct c => interpretWord c.toString
where
  interpretWord (w : String) : M Unit := do
    if let some op ← lookupLocal w then append op
    else
      let q ← completeName w
      match (← get).registry.immediate? q with
      | some f => invoke f
      | none => append (← callOp q)

/-! ## The kernel natives -/

def popToken : M Token := do return Token.ofBytes (← popBytes)

def pushToken (t : Token) : M Unit := do push (← newString t.toBytes)

/-- The constant a token stands for, if any (a literal string included). -/
def constOf (t : Token) : M (Option Value) := do
  match t with
  | .str b => return some (← newString b)
  | _ =>
    match Literal.ofToken? (← get).target t with
    | some (.ok v) => return some v
    | some (.error e) => fail e
    | none => return none

def curStruct : M TypeId := do
  match (← interp).structs with
  | t :: _ => return t
  | [] => fail "no structure is being defined"

def onTypes (f : Types → Except String Types) : M Unit := do
  let m ← get
  set { m with types := ← liftE (f m.types) }

def native (n : Native) : M Unit := do
  match n with
  | .nextToken => pushToken (← nextToken)
  | .pushbackToken => pushbackToken (← popToken)
  | .completeName => do
    let (s, literal) ← tokenName (← popToken)
    let q ← if literal then pure s else completeName s
    push (← newString q.toUTF8)
  | .parseConstant => do
    match ← constOf (← popToken) with
    | some v => push v; push (.ofBool true)
    | none => push (.ofBool false)
  | .literal => append (.const (← pop))
  | .compileCall => append (← callOp (← popString))
  | .interpretName => do
    let q ← popString
    match (← get).registry.immediate? q with
    | some f => invoke f
    | none => append (← callOp q)
  | .runInterpreter => startNested (← popString) .nestedDone
  | .forward => do
    let op ← jumpKind (← popInt) 0
    onCur fun b => .ok (b.ahead op)
  | .resolve => onCur Builder.resolve
  | .mark => onCur fun b => .ok b.mark
  | .backward => do
    let k ← popInt
    discard <| jumpKind k 0
    onCur (·.again fun t => match k with | 1 => .jumpIf t | 2 => .jumpIfNot t | _ => .jump t)
  | .csRoll => do let k ← popInt; onCur (·.csRoll k.toNat)
  | .csPick => do let k ← popInt; onCur (·.csPick k.toNat)
  | .csDrop => onCur Builder.csDrop
  | .compileRet => append .ret
  | .colon => colon
  | .semicolon => semicolon
  | .declareLocal => do
    let elems ← arrayValues (← popRef)
    let embed ← popBool
    let n ← popString
    match elems with
    | #[.type ty] => if embed then defineLocalEmbed n ty else defineLocal n ty
    | #[.int len, .type ty] =>
      if embed then defineLocalEmbedArray n len ty else defineLocalArray n len ty
    | _ => fail "invalid type reference"
  | .doLocal => do
    match ← lookupLocal (← popString) with
    | some op => append op; push (.ofBool true)
    | none => push (.ofBool false)
  | .startStruct => do
    let t ← typeNamed (← popString)
    onTypes (·.open t)
    let i ← interp
    setInterp { i with structs := t :: i.structs }
    push (.type t)
  | .endStruct => do
    let exported ← popBool
    let t ← curStruct
    if exported then exportName (← typeName t)
    let i ← interp
    setInterp { i with structs := i.structs.tail }
  | .addStructElement => do
    let elems ← arrayValues (← popRef)
    let embed ← popBool
    let raw ← popString
    let t ← curStruct
    let kind ← match elems with
      | #[.type ty] => pure (if embed then EltKind.embed ty false else .field ty)
      | #[.int n, .type ty] =>
        if n ≤ 0 then fail "array size must be positive"
        pure (if embed then EltKind.embeds n.toNat ty else .fields n.toNat ty)
      | _ => fail "invalid type reference"
    -- Each accessor's name is completed here, as written: a field `name`
    -- adds a getter to the imported `std::name` and defines `->name` in the
    -- current namespace. A qualified name, or a literal string, decorates
    -- its own namespace.
    let literal := raw.startsWith "\""
    let raw := if literal then (raw.drop 1).toString else raw
    let name ← if literal then pure raw else completeName raw
    let accessors ← if literal || Name.isQualified raw then pure #[]
      else kind.decorations.toArray.mapM fun (pre, suf) => do
        return (pre, suf, ← completeName (pre ++ raw ++ suf))
    onTypes (·.addElt t { name, kind, accessors })
  | .addStructExtend => do
    let base ← popType
    let t ← curStruct
    onTypes (·.addExtension t base)
  | .setNamespace => setNamespace (← popString)
  | .importNamespace => importNamespace (← popString)
  | .addAlias => do let dest ← popString; addAlias (← popString) dest
  | .exportName => do
    let n ← popString
    exportName (← completeName n)
  | .findType => do
    match (← get).types.lookup? (← popString) with
    | some t => push (.type t); push (.ofBool true)
    | none => push (.ofBool false)
  | .addExtern => do
    let cname ← popString
    let types (vs : Array Value) : M (Array TypeId) := vs.mapM fun
      | .type t => pure t
      | _ => fail "extern: expected types"
    let results ← types (← arrayValues (← popRef))
    let params ← types (← arrayValues (← popRef))
    let name ← popString
    unless cname.length > 0 && cname.all (fun c => c.isAlphanum || c == '_') &&
        !(cname.front.isDigit) do
      fail s!"extern {name}: {cname} is not a C identifier"
    for t in results do
      unless t == TypeId.bool || t == TypeId.int || (TypeId.kind? t).isSome do
        fail s!"extern {name}: results must be booleans or integers"
    let i := (← get).externs.size
    modify fun m => { m with externs := m.externs.push { name, params, results, cname } }
    discard <| register name params (.prim name (.callExtern i params.size))
  | .typeNamed => push (.type (← typeNamed (← popString)))
  | .depth => push (.int (← depth))
  | .isCompiling => push (.ofBool (← get).compiling)
  | .addEntry => do
    let n ← popString
    unless (← get).entryPoints.contains n do
      modify fun m => { m with entryPoints := m.entryPoints.push n }
  | .debugStack => do
    let d ← depth
    emit "STACK:".toUTF8
    for k in [0:d] do
      emit " ".toUTF8
      emit (← render (← peek (d - 1 - k)))
    emit "\n".toUTF8

/-! ## The transition function -/

def execPrim (p : Prim) : M Unit := do
  match (← get).fast p with
  | .push v => modify fun m => { m with stack := m.stack.push v }
  | .drop => modify fun m => { m with stack := m.stack.pop }
  | .top1 v => modify fun m => { m with stack := m.stack.pop.push v }
  | .top2 v => modify fun m => { m with stack := m.stack.pop.pop.push v }
  | .general =>
    match p with
    | .interpStep level stop => interpStep level stop
    | .nestedDone => do push (← newObjectArray (← popMark))
    | .startFunction name imm exp => startFunction name imm exp
    | .native n => native n
    | p => runtime p

/-- Runs a function: a frame for code, at once for a primitive. -/
@[inline] def callFn (f : FnId) : M Unit := do
  countCall f
  match (← get).fns[f]? with
  | some (.code c) => enterCode c
  | some (.prim _ p) => execPrim p
  | none => fail s!"invalid function {f}"

def localChunk (a : Nat) : M Addr := do
  match (← topFrame).arrays[a]? with
  | some c => return c
  | none => fail "invalid local array"

def exec (op : Op) : M Unit := do
  match op with
  | .call name id => callFn (← resolve name id)
  | .callFn f => callFn f
  | .const v => push v
  | .getLocal i => do
    let f ← topFrame
    push (← readSlot (f.locals[i]?.getD none) s!"local variable {i}")
  | .putLocal i ty => do
    let v ← pop
    needsWrite v ty "a local variable"
    modify fun m => { m with frames := Frames.setLocal m.frames i v }
  | .getLocalIdx a => do
    let c ← localChunk a
    let j ← chunkIndex c (← popInt)
    let n := ((← topFrame).arrayNames[a]?).getD s!"#{a}"
    push (← readSlot (← slotAt c j) s!"element {j} of local array {n}")
  | .putLocalIdx a ty => do
    let c ← localChunk a
    let j ← chunkIndex c (← popInt)
    let v ← pop
    needsWrite v ty "a local array"
    chunkSet c j (some v)
  | .refLocal i => do push (.ref (← topFrame).embeds[i]! false)
  | .refLocalIdx a => do
    let c ← localChunk a
    let j ← chunkIndex c (← popInt)
    push (← readSlot (← slotAt c j) "local instance")
  | .viewLocal a aty => do
    let c ← localChunk a
    let dst ← popArray aty
    needRw dst.ro
    heapU fun h => h.viewChunk dst.addr c
  | .jump t => jumpTo t
  | .jumpIf t => do
    if ← popBool then jumpTo t
  | .jumpIfNot t => do
    unless ← popBool do jumpTo t
  | .ret => popFrame
  | .prim p => execPrim p

/-- Executes the next opcode of the top frame. -/
def stepM : M Unit := do
  -- The instruction pointer moves first, alone, which compiles to an update
  -- in place of that one field.
  let ip ← modifyGet fun m => (m.ip, { m with ip := m.ip + 1 })
  let m ← get
  match m.code[ip]? with
  | some op => exec op
  | none =>
    if m.frames.isEmpty then fail "no frame"
    else fail "execution fell off the end of a function"

end M

/-- An error with where it happened: the last token read (or the one the
lexer could not read), and the functions being run, innermost first. -/
structure Err where
  msg : String
  file : String
  pos : Pos
  trace : List String
  deriving Repr

instance : ToString Err where
  toString e :=
    s!"{e.file}:{e.pos}: {e.msg}" ++
      String.join (e.trace.map fun n => s!"\n  in {n}")

namespace Machine

@[inline] def halted (m : Machine) : Bool := m.frames.isEmpty

/-- One opcode; on an error, also the machine the failed opcode left, which
is only good for its output (`runFor`). The machine before the step is not
kept, so that every part of it is updated in place: an opcode that waits for
input changes nothing but `waiting` (`M.waitForInput`). -/
@[inline] def advance (m : Machine) : Except (Err × Machine) Machine :=
  match M.stepM.run m with
  | .ok _ m' => .ok m'
  | .error msg m' =>
    .error ({ msg, file := m'.interp.file, pos := m'.interp.pos,
              trace := (m'.frames.toList.reverse.map (·.name)).filter (· != "<interpreter>") }, m')

/-- The transition function: one opcode. An opcode that waits for input
leaves the machine as it was, flagged `waiting`. -/
def step (m : Machine) : Except Err Machine :=
  match m.advance with
  | .ok m' => .ok m'
  | .error (e, _) => .error e

theorem step_ok_iff {m m' : Machine} : m.step = .ok m' ↔ m.advance = .ok m' := by
  cases h : m.advance <;> simp [step, h]

/-- Runs at most `fuel` steps; stops early once halted or waiting for
input. On an error, also returns the machine the failing step left, whose
output has not been taken yet. -/
def runFor (m : Machine) : Nat → Except (Err × Machine) Machine
  | 0 => .ok m
  | fuel + 1 =>
    if m.halted then .ok m
    else if m.waiting then .ok m
    else match m.advance with
      | .ok m' => m'.runFor fuel
      | .error e => .error e

/-- Prepares to interpret a source: a fresh interpreter state (namespace
`def`, the aliases of `std`, a top-level automatic builder) and the loop
frame. Functions, types and export lists carry over between sources. -/
def beginSource (m : Machine) (file : String) (src : ByteArray) : Except Err Machine :=
  let i : Interp := { sources := [Lexer.ofBytes file src], file, builders := #[{ auto := true, name := "<top level>" }] }
  let f := M.loopFrame 0 none
  match (M.setNamespace "def").run { m with interp := i, frames := #[f], code := f.ops, ip := f.ip } with
  | .ok _ m' => .ok m'
  | .error msg _ => .error { msg, file, pos := {}, trace := [] }

/-- Takes the pending output. -/
def takeOut (m : Machine) : ByteArray × Machine :=
  (m.out, { m with out := .empty })

/-- Takes the pending warnings. -/
def takeWarnings (m : Machine) : ByteArray × Machine :=
  (m.warnings, { m with warnings := .empty })

/-- Supplies input, dropping what was read, and lets a waiting machine run
again. -/
def feed (m : Machine) (b : ByteArray) : Machine :=
  { m with input := m.input.extract m.inPos m.input.size ++ b, inPos := 0, waiting := false }

/-- Tells the machine no more input will come. -/
def endInput (m : Machine) : Machine :=
  { m with inEnd := true, waiting := false }

end Machine

end T1k
