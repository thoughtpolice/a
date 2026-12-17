-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Concrete.Parse
public import Tuna.Concrete.MemFile
public import Tuna.Externs
public import Tuna.IR.Syntax

/-!
# Elaboration

From the surface syntax (`Tuna.Surface`) to the typed IR (`Tuna.IR.Syntax`):
names become positions, types are checked, and a design that elaborates
is well typed by construction, like every other `Design`. `Design.parse`
parses and elaborates a text in one go.

- **Names.** An instance is looked up in the scope of its module, which
  lists the module's instance declarations in the order written, and a
  method in the instance's interface, value methods first; a variable is
  the innermost binder of its name, and becomes a de Bruijn `Var`. A
  method's argument has the name the method's declaration gives it, and
  is the context's `arg`, which is how the IR names it.
- **Types.** Elaboration is bidirectional: an action is elaborated against
  the type its position requires where there is one (an argument, a
  condition, a body, a branch, an operand whose sibling has a type) and
  otherwise synthesizes its type. A literal without a width, and
  `abort`, only check, but that a binary literal where nothing gives it a
  width has as many bits as digits; `(e : bits n)` gives a type where none
  is known.
  Operators fix the result types as `Tuna.IR.Prims` does, and every mismatch
  is reported with both types. `&&` and `||` are `&` and `|` on bool
  operands.
- **Bundles.** A bundle is its bits in the IR; beside the IR's type the
  elaborator keeps the type as written where it knows it (`surfaceTy`), so
  that a field access, `e.f`, is the slice of `e` that holds the field.
- **Calls.** `q.m` and `q.m()` pass unit's value; `q.m(a, d)` passes
  `a ++ d`, the two widths summing to the argument's, which is how a
  memory's write takes its address and data (`Mem.iface`).
- **Modules.** A module's ports are its interface's clock and reset
  ports, in the order written; the top module's are the design's. Every
  method of the interface has one body and every body a method; a
  schedule is per clock, one for a clock, on a clock port of the module,
  and becomes `Body.perClock`. Names are unique where they are looked up:
  the instances of a module, its rules, its interface's methods. What is
  a well-formedness question rather than a typing one (ports declared
  twice, which the IR holds as written; clocks of registers, rules and
  methods; whether a binding's resets agree in clock and kind; what a
  schedule leaves out) is left to `Design.problems`, which `tuna check`
  reports as it does for a design written in Lean.
- **Bindings.** An instance's binding names a port of the enclosing module
  for each of the instance's: an extern's lists its clocks, then its
  resets, which become its interface's ports (an extern names its
  parent's ports); a sub-module's, one for each of its ports, clocks then
  resets, in the order its header lists them, a clock for a clock and a
  reset for a reset. A name that is not a port of the right sort, and a
  binding of the wrong length, are errors at the name or the binding.
- **Reset levels.** A module reads a reset port only through a level it
  declares, `reset lvl = rst` (`Module.rst`), as `lvl.asserted`; the
  reset must be a reset port of the module. Nothing is added: a module has
  the instances it declares, and `tuna print` writes every level.
- **Memories.** The initial contents are one value for every entry, the
  entries from address 0, the rest holding 0, one value for every entry
  but those given by address, each given once, or the image of a file
  (`file "rom.hex"`, `Tuna.MemFile`), read for the memory's widths. The
  elaborator does no IO: the files are given to it by the path the design
  writes (`Images`), and a file it is not given, one that could not be
  read and one whose image does not fit are errors at the path, the
  latter with the file's line. A memory larger than the backends support
  (`Mem.unsupported?`) is an error, with their message.
-/

@[expose] public section

namespace Tuna.Elab

open Surface (Pos Error SType listing)

/-- Elaboration: a result or an error at a position. -/
abbrev M := Except Error

/-- Fails at `pos`. -/
def fail {α : Type} (pos : Pos) (msg : String) : M α := .error ⟨pos, msg⟩

/-- The image files a design names (`file "rom.hex"`), by the path as the
design writes it: the contents of each, or why it could not be read. The
driver reads them, relative to the design file's directory
(`Driver.filesToRead`). -/
abbrev Images := List (String × Except String String)

/-- The image of the file `path` that the design names at `pos`, for a
memory of `2 ^ addr` entries of `data` bits (`MemFile.read`): an error at
`pos` if it was not given or could not be read, or if it does not read, with
the file's line. -/
def readImage (images : Images) (pos : Pos) (path : String) (addr data : Nat) :
    M MemFile.Image :=
  match images.lookup path with
  | none => fail pos s!"cannot read {path}"
  | some (.error why) => fail pos s!"cannot read {path}: {why}"
  | some (.ok text) =>
    match MemFile.read path text addr data with
    | .ok img => .ok img
    | .error e => fail pos s!"{path}:{e.line}: {e.msg}"

/-! ## Actions -/

/-- Whether the action has a type of its own, without one from its
position: everything but `abort`, a literal without a width, operations
whose operands have none, and statements that end in one. It decides
which operand of an operator, and which branch of an `if`, is elaborated
first, to give the other its type. `Action.synth` in
`Tuna.Concrete.Pretty` is its counterpart, which decides where the printer
writes a type. -/
def synth : Surface.Expr → Bool
  | .lit l => l.width.isSome
  | .abort _ | .unmatched _ => false
  | .let_ _ _ _ b => synth b
  | .seq _ _ b => synth b
  | .ite _ _ t e => synth t || synth e
  | .binop _ op a b =>
    match op with
    | .and | .or | .xor | .add | .sub | .mul => synth a || synth b
    | .shl | .lshr | .ashr => synth a
    | _ => true
  | _ => true

/-- `r` at the type `τ`, if it has it; `what` says what `r` is. -/
def checkTy {S : Scope} {Γ : Ctx} (pos : Pos) (what : String) (r : Σ τ, Action S Γ τ) (τ : Ty) :
    M (Action S Γ τ) :=
  if h : r.1 = τ then .ok (h ▸ r.2)
  else fail pos s!"type mismatch in {what}: expected {τ.name}, found {r.1.name}"

/-- The variable at de Bruijn index `k` of `Γ`, with its type. -/
def lookupVar : (Γ : Ctx) → Nat → Option (Σ τ, Var Γ τ)
  | [], _ => none
  | (_, τ) :: _, 0 => some ⟨τ, .here⟩
  | _ :: Γ, k + 1 => (lookupVar Γ k).map fun r => ⟨r.1, .there r.2⟩

/-- A method of an interface: one of its value methods or one of its
action methods. -/
inductive Meth (I : Interface) where
  | value (m : Fin I.values.length)
  | action (m : Fin I.actions.length)

/-- The method's argument type. -/
def Meth.arg {I : Interface} : Meth I → Ty
  | .value m => I.values[m].arg
  | .action m => I.actions[m].arg

/-- The method called `name`, a value method if there is one. -/
def findMeth (I : Interface) (name : String) : Option (Meth I) :=
  match I.values.findFinIdx? (·.name == name) with
  | some m => some (.value m)
  | none => (I.actions.findFinIdx? (·.name == name)).map .action

/-- The names of an interface's methods, values first. -/
def methodNames (I : Interface) : List String :=
  I.values.map (·.name) ++ I.actions.map (·.name)

/-- Instance `inst` and its method `meth`. -/
def resolve (S : Scope) (pos : Pos) (inst meth : String) :
    M ((i : Fin S.length) × Meth S[i].2) :=
  match S.findFinIdx? (·.1 == inst) with
  | none =>
    match S with
    | [] => fail pos s!"unknown instance {inst}; the module has no instances"
    | _ => fail pos s!"unknown instance {inst}; the instances in scope are {listing (S.map (·.1))}"
  | some i =>
    let found : Option (Meth S[i].2) := findMeth S[i].2 meth
    match found with
    | some m => .ok ⟨i, m⟩
    | none =>
      fail pos s!"{inst} has no method {meth}; its methods are {listing (methodNames S[i].2)}"

/-- The call of method `m` of instance `i` on `a`, which must have the
method's argument type. -/
def mkCall {S : Scope} {Γ : Ctx} (pos : Pos) (what : String) (i : Fin S.length) :
    Meth S[i].2 → (Σ τ, Action S Γ τ) → M (Σ τ, Action S Γ τ)
  | .value m, a => do
    let a ← checkTy pos what a S[i].2.values[m].arg
    return ⟨_, .callValue i m a⟩
  | .action m, a => do
    let a ← checkTy pos what a S[i].2.actions[m].arg
    return ⟨_, .callAction i m a⟩

/-- A literal, at the width it has, or else at the width of `exp`, or else,
written in binary, at as many bits as it has digits. -/
def elabLit {S : Scope} {Γ : Ctx} (l : Surface.Lit) (exp : Option Ty) :
    M (Σ τ, Action S Γ τ) :=
  match l.width <|> exp.map (·.width) <|> l.digits with
  | none =>
    fail l.pos s!"literal {l.value} has no width here; write it with one, {l.value}#w"
  | some w =>
    if l.value < 2 ^ w then .ok ⟨.bits w, .const (BitVec.ofNat w l.value)⟩
    else fail l.pos s!"{l.value} does not fit in {w} bits"

/-- The arithmetic and bitwise operators: of those whose operands have one
type (`Surface.Binop.sameWidth`), the ones whose result has it too. -/
def arith : Surface.Binop → Bool
  | .and | .or | .xor | .add | .sub | .mul => true
  | _ => false

/-- An operator on two operands of type `σ`, applied. -/
def mkSame {S : Scope} {Γ : Ctx} (σ : Ty) (a b : Action S Γ σ) :
    Surface.Binop → Σ τ, Action S Γ τ
  | .and => ⟨.bits σ.width, .binop (Binop.and (σ := .bits σ.width)) a b⟩
  | .or => ⟨.bits σ.width, .binop (Binop.or (σ := .bits σ.width)) a b⟩
  | .xor => ⟨.bits σ.width, .binop (Binop.xor (σ := .bits σ.width)) a b⟩
  | .add => ⟨.bits σ.width, .binop (Binop.add (σ := .bits σ.width)) a b⟩
  | .sub => ⟨.bits σ.width, .binop (Binop.sub (σ := .bits σ.width)) a b⟩
  | .mul => ⟨.bits σ.width, .binop (Binop.mul (σ := .bits σ.width)) a b⟩
  | .eq => ⟨.bool, .binop (Binop.eq (σ := .bits σ.width)) a b⟩
  | .ult => ⟨.bool, .binop (Binop.ult (σ := .bits σ.width)) a b⟩
  | .ule => ⟨.bool, .binop (Binop.ule (σ := .bits σ.width)) a b⟩
  | .slt => ⟨.bool, .binop (Binop.slt (σ := .bits σ.width)) a b⟩
  | _ => ⟨.bool, .binop (Binop.sle (σ := .bits σ.width)) a b⟩

/-- An operator whose operands' types are independent, applied. -/
def mkOther {S : Scope} {Γ : Ctx} (σ₁ σ₂ : Ty) (a : Action S Γ σ₁) (b : Action S Γ σ₂) :
    Surface.Binop → Σ τ, Action S Γ τ
  | .shl => ⟨.bits σ₁.width, .binop (Binop.shl (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) a b⟩
  | .lshr => ⟨.bits σ₁.width, .binop (Binop.lshr (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) a b⟩
  | .ashr => ⟨.bits σ₁.width, .binop (Binop.ashr (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) a b⟩
  | .concat =>
    ⟨.bits (σ₁.width + σ₂.width),
      .binop (Binop.concat (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) a b⟩
  | _ => ⟨.bool, .binop (Binop.sel (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) a b⟩

/-! ### Surface types

The IR has widths only, and a bundle is bits; but a field access, `e.f`,
needs the bundle `e` has. So the elaborator keeps the type as written
(`SType`) of what it can know it of, besides the IR's: a variable's, from
its `let`'s value or its method's declaration; a method's result, as the
interface writes it (a register's `rd0` and `rd1`, the register's type); a
field's; an ascription's (a constructor's, `Parse.constructor`); and
through `let`, `;` and `if`. Elsewhere it knows none, and a field of what
it knows none of is an error. -/

/-- What the elaborator knows of a module besides its scope: which of its
instances are memories, the design's bundle types, and the result type of
each value method of each instance, as written (`surfaceRets`). -/
structure Info where
  mems : List Bool
  bundles : List Surface.Bundle
  rets : List (String × List (String × SType))

/-- The value methods' result types of an instance, as written: a
register's are its type. -/
def surfaceRets : Surface.Module → List (String × SType)
  | .reg _ _ ty .. => [("rd0", ty), ("rd1", ty)]
  | .extern _ _ _ si _ _ | .node _ _ _ si .. => si.values.map fun v => (v.name, v.ret)
  | .rst .. => [("asserted", .bool)]
  | .mem .. => []

/-- The result type of `inst.meth`, as written. -/
def Info.ret? (info : Info) (inst meth : String) : Option SType :=
  (info.rets.lookup inst).bind (·.lookup meth)

/-- The variables in scope, the innermost first, with their types as
written where they are known. -/
abbrev Vars := List (String × Option SType)

/-- The type of the field `f` of a value of type `t`, if `t` is a bundle
that has one. -/
def fieldTy? (bundles : List Surface.Bundle) (t : Option SType) (f : String) : Option Surface.Field :=
  match t with
  | some (.bundle b _) => (bundles.find? (·.name == b)).bind fun bd => bd.fields.find? (·.name == f)
  | _ => none

/-- The type of the fields `fs` in turn of a value of type `t`. -/
def fieldsTy? (bundles : List Surface.Bundle) : Option SType → List String → Option SType
  | t, [] => t
  | t, f :: fs => (fieldTy? bundles t f).bind fun fd => fieldsTy? bundles (some fd.ty) fs

/-- What `a.b.c`, written without arguments, is: fields of a variable, or a
call and fields of its result. The parser reads it as a name, and the
first part is a variable if one of a bundle type has that name (or one of
another type, and no instance does); otherwise the instance is the longest
dotted prefix that names one, a method follows it and fields the method,
or else the call is as written, `inst.meth`. -/
inductive Dotted where
  | var (x : String) (fields : List String)
  | call (inst meth : String) (fields : List String)

/-- How `inst.meth` reads (`Dotted`). -/
def dotted (info : Info) (vars : Vars) (inst meth : String) : Dotted :=
  let parts := inst.splitOn "." ++ [meth]
  let isInst (i : String) : Bool := (info.rets.lookup i).isSome
  match parts with
  | x :: fs =>
    match vars.lookup x with
    | some (some (.bundle ..)) => .var x fs
    | some _ => if isInst inst then .call inst meth [] else .var x fs
    | none =>
      let k? := ((List.range parts.length).reverse).find? fun k =>
        1 ≤ k && k + 1 < parts.length && isInst (".".intercalate (parts.take k))
      match k? with
      | some k => .call (".".intercalate (parts.take k)) (parts[k]?.getD "") (parts.drop (k + 1))
      | none => .call inst meth []
  | [] => .call inst meth []

/-- The type of the action as written, where the elaborator knows it (see
the section's docs). -/
def surfaceTy (info : Info) : Vars → Surface.Expr → Option SType
  | vars, .var _ x => (vars.lookup x).join
  | vars, .call _ inst meth =>
    match dotted info vars inst meth with
    | .var x fs => fieldsTy? info.bundles (vars.lookup x).join fs
    | .call i m fs => fieldsTy? info.bundles (info.ret? i m) fs
  | _, .call1 _ i m _ | _, .call2 _ i m _ _ => info.ret? i m
  | vars, .field _ e f => (fieldTy? info.bundles (surfaceTy info vars e) f).map (·.ty)
  | _, .ascribe _ _ t => some t
  | vars, .let_ _ x e b => surfaceTy info ((x, surfaceTy info vars e) :: vars) b
  | vars, .seq _ _ b => surfaceTy info vars b
  | vars, .ite _ _ t e =>
    -- `abort` has every type: a guard's `if c then b else abort` has `b`'s.
    match t, e, surfaceTy info vars t, surfaceTy info vars e with
    | _, .abort _, a, _ => a
    | .abort _, _, _, b => b
    | _, _, a, b => if a == b then a else none
  | _, _ => none

/-- The field `f`, at `pos`, of `r`, whose type as written is `t`: the slice
of `r` that holds it, and its type. -/
def elabField {S : Scope} {Γ : Ctx} (bundles : List Surface.Bundle) (pos : Pos) (f : String)
    (r : Σ τ, Action S Γ τ) (t : Option SType) : M ((Σ τ, Action S Γ τ) × SType) :=
  match t with
  | some (.bundle b _) =>
    match fieldTy? bundles t f with
    | some fd =>
      .ok (⟨.bits fd.ty.width, .unop (Unop.slice (σ := .bits r.1.width) fd.lo fd.ty.width) r.2⟩,
        fd.ty)
    | none =>
      let fields := ((bundles.find? (·.name == b)).map (·.fields.map (·.name))).getD []
      fail pos s!"{b} has no field {f}; its fields are {listing fields}"
  | _ =>
    let ty := (t.map SType.name).getD r.1.name
    fail pos s!"`.{f}` of a value of type {ty}, which is not a bundle; only a bundle has fields"

/-- The fields `fs`, at `pos`, of `r`, whose type as written is `t`, in turn. -/
def elabFields {S : Scope} {Γ : Ctx} (bundles : List Surface.Bundle) (pos : Pos) :
    List String → (Σ τ, Action S Γ τ) → Option SType → M (Σ τ, Action S Γ τ)
  | [], r, _ => .ok r
  | f :: fs, r, t => do
    let (r', t') ← elabField bundles pos f r t
    elabFields bundles pos fs r' (some t')

/-- The variable `x`, at `pos`. -/
def elabVar {S : Scope} (Γ : Ctx) (vars : Vars) (pos : Pos) (x : String) : M (Σ τ, Action S Γ τ) :=
  match (vars.map (·.1)).idxOf? x with
  | none => fail pos s!"unknown variable {x}"
  | some k =>
    match lookupVar Γ k with
    | some ⟨τ, v⟩ => .ok ⟨τ, .var v⟩
    | none => fail pos s!"unknown variable {x}"

/-- The call `inst.meth` without an argument, at `pos`. -/
def elabCall0 {S : Scope} {Γ : Ctx} (pos : Pos) (inst meth : String) : M (Σ τ, Action S Γ τ) := do
  let ⟨i, m⟩ ← resolve S pos inst meth
  if m.arg.width ≠ 0 then fail pos s!"{inst}.{meth} takes an argument, of type {m.arg.name}"
  mkCall pos s!"the argument of {inst}.{meth}" i m ⟨.unit, .const 0#0⟩

/-! ### Actions, elaborated -/

/-- An action of the module whose scope is `S` (`info` says which of its
instances are memories, and what types as written it knows), in the
context `Γ`, whose variables are `vars` with their types as written,
against the type `exp` if there is one. The result's type is `exp`'s
whenever that is given and the action has no type of its own; otherwise
the caller compares the two (`checkTy`). -/
def elabExpr (S : Scope) (info : Info) :
    (Γ : Ctx) → Vars → Surface.Expr → Option Ty → M (Σ τ, Action S Γ τ)
  | _, _, .lit l, exp => elabLit l exp
  | Γ, vars, .var pos x, _ => elabVar Γ vars pos x
  | _, _, .abort pos, exp =>
    match exp with
    | some τ => .ok ⟨τ, .abort⟩
    | none => fail pos "the type of `abort` is not known here; give it one, `(abort : bits n)`"
  | Γ, vars, .let_ _ x e body, exp => do
    let ⟨σ, e'⟩ ← elabExpr S info Γ vars e none
    let ⟨τ, b'⟩ ← elabExpr S info ((x, σ) :: Γ) ((x, surfaceTy info vars e) :: vars) body exp
    return ⟨τ, .let_ x e' b'⟩
  | Γ, vars, .seq _ a b, exp => do
    let a' ← checkTy a.pos "a statement before `;`" (← elabExpr S info Γ vars a (some .unit)) .unit
    let ⟨τ, b'⟩ ← elabExpr S info Γ vars b exp
    return ⟨τ, .seq a' b'⟩
  | Γ, vars, .ite _ c t e, exp => do
    let c' ← checkTy c.pos "the condition" (← elabExpr S info Γ vars c (some .bool)) .bool
    match exp with
    | some τ =>
      let t' ← checkTy t.pos "the `then` branch" (← elabExpr S info Γ vars t (some τ)) τ
      let e' ← checkTy e.pos "the `else` branch" (← elabExpr S info Γ vars e (some τ)) τ
      return ⟨τ, .ite c' t' e'⟩
    | none =>
      if synth t || !synth e then
        let ⟨τ, t'⟩ ← elabExpr S info Γ vars t none
        let e' ← checkTy e.pos "the `else` branch" (← elabExpr S info Γ vars e (some τ)) τ
        return ⟨τ, .ite c' t' e'⟩
      else
        let ⟨τ, e'⟩ ← elabExpr S info Γ vars e none
        let t' ← checkTy t.pos "the `then` branch" (← elabExpr S info Γ vars t (some τ)) τ
        return ⟨τ, .ite c' t' e'⟩
  | Γ, vars, .unop _ op a, _ => do
    let ⟨σ, a'⟩ ← elabExpr S info Γ vars a none
    match op with
    | .not => return ⟨.bits σ.width, .unop (Unop.not (σ := .bits σ.width)) a'⟩
    | .zext w => return ⟨.bits w, .unop (Unop.zext (σ := .bits σ.width) w) a'⟩
    | .sext w => return ⟨.bits w, .unop (Unop.sext (σ := .bits σ.width) w) a'⟩
    | .slice lo len => return ⟨.bits len, .unop (Unop.slice (σ := .bits σ.width) lo len) a'⟩
    | .repeat k => return ⟨.bits (σ.width * k), .unop (Unop.repeat (σ := .bits σ.width) k) a'⟩
  | Γ, vars, .binop pos op a b, exp => do
    let what := s!"the operands of `{op.symbol}`"
    if op == .land || op == .lor then
      -- `&` and `|` on bool operands, and only on those.
      let a' ← checkTy a.pos what (← elabExpr S info Γ vars a (some .bool)) .bool
      let b' ← checkTy b.pos what (← elabExpr S info Γ vars b (some .bool)) .bool
      return mkSame .bool a' b' (if op == .land then .and else .or)
    else if op.sameWidth then
      if synth a then
        let ⟨σ, a'⟩ ← elabExpr S info Γ vars a none
        let b' ← checkTy b.pos what (← elabExpr S info Γ vars b (some σ)) σ
        return mkSame σ a' b' op
      else if synth b then
        let ⟨σ, b'⟩ ← elabExpr S info Γ vars b none
        let a' ← checkTy a.pos what (← elabExpr S info Γ vars a (some σ)) σ
        return mkSame σ a' b' op
      else
        match exp, arith op with
        | some τ, true =>
          let a' ← checkTy a.pos what (← elabExpr S info Γ vars a (some τ)) τ
          let b' ← checkTy b.pos what (← elabExpr S info Γ vars b (some τ)) τ
          return mkSame τ a' b' op
        | _, _ =>
          match a with
          | .lit ⟨_, _, _, some _⟩ =>
            -- A binary literal, whose digits give its width.
            let ⟨σ, a'⟩ ← elabExpr S info Γ vars a none
            let b' ← checkTy b.pos what (← elabExpr S info Γ vars b (some σ)) σ
            return mkSame σ a' b' op
          | _ =>
            fail pos (s!"{what} have no width here; write one of them with one, " ++
              "as 1#w, or (e : bits w)")
    else
      -- A shift's first operand has the result's type, which may be known.
      let ar : Σ τ, Action S Γ τ ←
        match exp, synth a, op with
        | some τ, false, .shl | some τ, false, .lshr | some τ, false, .ashr => do
          pure ⟨τ, ← checkTy a.pos what (← elabExpr S info Γ vars a (some τ)) τ⟩
        | _, _, _ => elabExpr S info Γ vars a none
      let ⟨σ₁, a'⟩ := ar
      let ⟨σ₂, b'⟩ ← elabExpr S info Γ vars b none
      return mkOther σ₁ σ₂ a' b' op
  | Γ, vars, .call pos inst meth, _ =>
    match dotted info vars inst meth with
    | .var x fs => do elabFields info.bundles pos fs (← elabVar Γ vars pos x) (vars.lookup x).join
    | .call i m fs => do elabFields info.bundles pos fs (← elabCall0 pos i m) (info.ret? i m)
  | Γ, vars, .field pos e f, _ => do
    let r ← elabExpr S info Γ vars e none
    return (← elabField info.bundles pos f r (surfaceTy info vars e)).1
  | Γ, vars, .call1 pos inst meth a, _ => do
    let ⟨i, m⟩ ← resolve S pos inst meth
    mkCall a.pos s!"the argument of {inst}.{meth}" i m (← elabExpr S info Γ vars a (some m.arg))
  | Γ, vars, .call2 pos inst meth hi lo, _ => do
    let ⟨i, m⟩ ← resolve S pos inst meth
    let w := m.arg.width
    let what := s!"the arguments of {inst}.{meth}"
    let args : M ((Σ τ, Action S Γ τ) × (Σ τ, Action S Γ τ)) := do
      if synth hi then
        let h ← elabExpr S info Γ vars hi none
        if w < h.1.width then
          fail hi.pos s!"{what} have {w} bits together, and the first alone has {h.1.width}"
        let τ := Ty.bits (w - h.1.width)
        pure (h, ⟨τ, ← checkTy lo.pos what (← elabExpr S info Γ vars lo (some τ)) τ⟩)
      else if synth lo then
        let l ← elabExpr S info Γ vars lo none
        if w < l.1.width then
          fail lo.pos s!"{what} have {w} bits together, and the second alone has {l.1.width}"
        let τ := Ty.bits (w - l.1.width)
        pure (⟨τ, ← checkTy hi.pos what (← elabExpr S info Γ vars hi (some τ)) τ⟩, l)
      else if info.mems[i.val]?.getD false then
        -- A memory's write: an address and an entry, the types of its read.
        let τa := S.valueArg i.val 0
        let τd := S.valueRet i.val 0
        let h ← checkTy hi.pos what (← elabExpr S info Γ vars hi (some τa)) τa
        let l ← checkTy lo.pos what (← elabExpr S info Γ vars lo (some τd)) τd
        pure (⟨τa, h⟩, ⟨τd, l⟩)
      else fail pos s!"the widths of {what} are not known here; give one of them a width"
    let (⟨σ₁, h⟩, ⟨σ₂, l⟩) ← args
    mkCall pos what i m
      ⟨_, .binop (Binop.concat (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) h l⟩
  | _, _, .unmatched pos, exp =>
    match exp with
    | some τ =>
      if τ.width = 0 then elabLit ⟨pos, 0, some 0, none⟩ exp
      else
        fail pos (s!"a `match` without `| _ =>` does nothing when no arm matches, so its " ++
          s!"arms are of type unit, not {τ.name}")
    | none => elabLit ⟨pos, 0, some 0, none⟩ none
  | Γ, vars, .ascribe _ e t, _ => do
    let w := t.width
    let e' ← checkTy e.pos "the action ascribed" (← elabExpr S info Γ vars e (some (.bits w)))
      (.bits w)
    return ⟨.bits w, e'⟩

/-! ## Modules -/

/-- Fails at the later of two equal names; `what` is what they name. -/
def noDups (what : String) (xs : List (Pos × String)) : M Unit :=
  go [] (xs.mergeSort fun a b => a.1.line < b.1.line || (a.1.line == b.1.line && a.1.col ≤ b.1.col))
where
  /-- With `seen` the names before. -/
  go (seen : List String) : List (Pos × String) → M Unit
    | [] => .ok ()
    | (p, n) :: rest =>
      if seen.contains n then fail p s!"{what} {n} is declared twice" else go (n :: seen) rest

/-- A literal as a value of `w` bits: a register's initial value, or a
memory's entry. -/
def litBits (what : String) (w : Nat) (l : Surface.Lit) : M (BitVec w) := do
  if let some w' := l.width then
    if w' ≠ w then
      fail l.pos s!"type mismatch in {what}: expected {(Ty.bits w).name}, found {(Ty.bits w').name}"
  if l.value < 2 ^ w then return BitVec.ofNat w l.value
  else fail l.pos s!"{l.value} does not fit in {w} bits"

/-- An interface on the ports `ps`, whose methods have distinct names: the
clock ports and the reset ports in the order written. -/
def elabIface (ps : List Surface.Port) (si : Surface.Iface) : M Interface := do
  noDups "method" (si.values.map (fun v => (v.pos, v.name)) ++ si.actions.map fun a => (a.pos, a.name))
  return ⟨ps.filterMap (fun | .clock _ c => some c | .reset .. => none),
    ps.filterMap (fun | .reset _ r k p c => some ⟨r, c, k, p⟩ | .clock .. => none),
    si.values.map fun v => ⟨v.name, .bits v.arg.width, .bits v.ret.width, v.clock⟩,
    si.actions.map fun a => ⟨a.name, .bits a.arg.width, a.clock⟩⟩

/-- `the clocks of this module are …` or `this module has no clocks`, for
messages; likewise for resets. -/
def inScope (what : String) (names : List String) : String :=
  match names with
  | [] => s!"this module has no {what}s"
  | _ => s!"the {what}s of this module are {listing names}"

/-- The clock port `x` of the module whose ports are `P`, which a binding
names at `pos`. -/
def boundClock (P : Interface) (pos : Pos) (x : String) : M String :=
  if P.clocks.contains x then .ok x
  else
    fail pos s!"{x} is not a clock of this module; {inScope "clock" P.clocks}"

/-- The reset port `x` of the module whose ports are `P`, which a binding
or a level names at `pos`. -/
def boundReset (P : Interface) (pos : Pos) (x : String) : M ResetPort :=
  match P.resetPort? x with
  | some r => .ok r
  | none => fail pos s!"{x} is not a reset of this module; {inScope "reset" (P.resets.map (·.name))}"

/-- The ports of an extern connected as `b` says, in the module whose ports
are `P`: the clocks it names, then the resets, each a port of `P` of its
sort; a clock after a reset is an error. An extern's reset port is the
module's of its name, clock and kind, and active high whatever the
module's polarity: what the extern sees is whether the reset is asserted,
which the backends' glue gives its `rst` and `arst` (`Polarity`). -/
def externPorts (P : Interface) (name : String) (b : Surface.Binding) :
    M (List String × List ResetPort) := do
  let mut clocks : Array String := #[]
  let mut resets : Array ResetPort := #[]
  for (pos, x) in b do
    if P.clocks.contains x then
      if !resets.isEmpty then
        fail pos (s!"{x} is a clock, after a reset; the binding of {name} lists its clocks, " ++
          "then its resets")
      clocks := clocks.push x
    else
      match P.resetPort? x with
      | some r => resets := resets.push { r with polarity := .high }
      | none =>
        fail pos (s!"{x} is not a port of this module; {inScope "clock" P.clocks}, and " ++
          s!"{(inScope "reset" (P.resets.map (·.name))).replace "this module has" "it has"}")
  return (clocks.toList, resets.toList)

/-- How a sub-module `name` whose ports are `ps` is connected, as `b`
says, in the module whose ports are `P`, at `pos`: a name of `P`'s for
each of its ports, clocks then resets in the order of its header, a clock
for a clock and a reset for a reset, positionally (`Binding.ofLists`).
Whether a reset is connected to one on the right clock and of the right
kind is well-formedness's to say (`Problem.boundResetMismatch`), as the IR
holds the design as written. -/
def nodeBinding (P : Interface) (pos : Pos) (name : String) (ps : List Surface.Port)
    (b : Surface.Binding) : M Tuna.Binding := do
  let clocks := ps.filter fun | .clock .. => true | _ => false
  let resets := ps.filter fun | .reset .. => true | _ => false
  let order : List Surface.Port := clocks ++ resets
  if order.length != b.length then
    let given := if b.length == 1 then "1 is connected" else s!"{b.length} are connected"
    let has := match order with
      | [] => "no ports"
      | [p] => s!"1 port, {p.name}"
      | _ => s!"{order.length} ports, {listing (order.map Surface.Port.name)}"
    -- At the binding, which is the instance's, where a named module's own
    -- position is its definition's.
    fail ((b.head?.map (·.1)).getD pos) s!"{name} has {has}, and {given}"
  let mut clockPairs : Array (String × String) := #[]
  let mut resetPairs : Array (String × String) := #[]
  for (port, (bpos, x)) in order.zip b do
    match port with
    | .clock _ c => clockPairs := clockPairs.push (c, ← boundClock P bpos x)
    | .reset _ r _ _ _ => resetPairs := resetPairs.push (r, (← boundReset P bpos x).name)
  return Tuna.Binding.ofLists clockPairs.toList resetPairs.toList

/-- The body of every value method of `vs`, from the method declarations
`ms`; `pos` says where a method is declared, for one without a body, and
`argTy` the type of its argument as written. -/
def elabValueBodies (S : Scope) (info : Info) (pos : String → Pos) (argTy : String → Option SType)
    (ms : List Surface.Method) : (vs : List ValueSig) → M (ValueBodies S vs)
  | [] => .ok .nil
  | v :: vs => do
    let some m := ms.find? (·.name == v.name)
      | fail (pos v.name)
          s!"value method {v.name} has no body; write it as `method {v.name}(arg) = ...`"
    let b ← elabExpr S info [("arg", v.arg)] [(m.param, argTy v.name)] m.body (some v.ret)
    let b ← checkTy m.body.pos s!"the body of {v.name}" b v.ret
    return .cons b (← elabValueBodies S info pos argTy ms vs)

/-- The body of every action method of `as`; see `elabValueBodies`. -/
def elabActionBodies (S : Scope) (info : Info) (pos : String → Pos) (argTy : String → Option SType)
    (ms : List Surface.Method) : (as : List ActionSig) → M (ActionBodies S as)
  | [] => .ok .nil
  | a :: as => do
    let some m := ms.find? (·.name == a.name)
      | fail (pos a.name)
          s!"action method {a.name} has no body; write it as `method {a.name}(arg) = ...`"
    let b ← elabExpr S info [("arg", a.arg)] [(m.param, argTy a.name)] m.body (some .unit)
    let b ← checkTy m.body.pos s!"the body of {a.name}" b .unit
    return .cons b (← elabActionBodies S info pos argTy ms as)

/-- An item of a schedule of a module whose scope is `S`, interface `I`
and rules `rules`. -/
def elabSchedItem {S : Scope} {I : Interface} (rules : List (Rule S)) :
    Surface.SchedItem → M (SchedItem S I rules.length)
  | .rule pos n =>
    match rules.findFinIdx? (·.name == n) with
    | some i => .ok (.rule i)
    | none => fail pos s!"no rule named {n} in this module; its rules are {listing (rules.map (·.name))}"
  | .inst pos n =>
    match S.findFinIdx? (·.1 == n) with
    | some j => .ok (.inst j)
    | none => fail pos s!"no instance named {n} in this module"
  | .value pos n =>
    match I.values.findFinIdx? (·.name == n) with
    | some m => .ok (.value m)
    | none => fail pos s!"no value method named {n} in this module's interface"
  | .action pos n =>
    match I.actions.findFinIdx? (·.name == n) with
    | some m => .ok (.action m)
    | none => fail pos s!"no action method named {n} in this module's interface"

/-- The image of an extern instance `name` whose memory has `2 ^ a`
entries of `d` bits, written as a memory's contents are (`MemInit`): the
entries that do not hold 0, in address order (`MemFile.Image`). A value
without a width takes `d`; every value must fit, and every address be one
of the memory's. -/
def elabImage (images : Images) (name : String) (a d : Nat) : Surface.MemInit → M MemFile.Image
  | .all l => do
    let v ← litBits s!"the image of {name}" d l
    pure (if v = 0 then [] else (List.range (2 ^ a)).map (·, v.toNat))
  | .entries pos ls => do
    if 2 ^ a < ls.length then
      fail pos s!"{name}'s memory has {2 ^ a} entries, and {ls.length} values are given"
    let vs ← ls.mapM (litBits s!"an entry of the image of {name}" d)
    pure (MemFile.normalize (vs.zipIdx.map fun (v, k) => (k, v.toNat)))
  | .sparse dl es => do
    let dv ← litBits s!"the image of {name}" d dl
    let mut given : List Nat := []
    let mut entries : Array (Nat × Nat) := #[]
    for (p, k, l) in es do
      if 2 ^ a ≤ k then
        fail p s!"{name}'s memory has {2 ^ a} entries, and {k} is not the address of one"
      if given.contains k then fail p s!"the entry at {k} of the image of {name} is given twice"
      given := k :: given
      entries := entries.push (k, (← litBits s!"an entry of the image of {name}" d l).toNat)
    let base := if dv = 0 then [] else (List.range (2 ^ a)).map (·, dv.toNat)
    pure (MemFile.normalize (base ++ entries.toList))
  | .file pos path => readImage images pos path a d

/-- The reset namespace of a module whose ports are `ps`, with interface
`I`, and whose derived resets are `derived` (`Body.resetSpace`): `I` with
the derived resets after its reset ports. A derived reset is named once
among the ports and the derived resets, and is on one of the clock
ports. -/
def derivedSpace (ps : List Surface.Port) (I : Interface) (derived : List Surface.DerivedReset) :
    M Interface := do
  let mut seen : List String := []
  for d in derived do
    if ps.any (·.name == d.name) then
      fail d.pos s!"the derived reset {d.name} is named as a port of this module"
    if seen.contains d.name then fail d.pos s!"the derived reset {d.name} is declared twice"
    seen := d.name :: seen
    if !I.clocks.contains d.clock then
      fail d.pos s!"{d.clock} is not a clock of this module; {inScope "clock" I.clocks}"
  return { I with resets := I.resets ++ derived.map fun d => ⟨d.name, d.clock, d.kind, d.polarity⟩ }

/-- The children of a node, from the list of them with their names. -/
def toChildren : (l : List (String × Σ I, Tuna.Module I)) → Children (l.map fun c => (c.1, c.2.1))
  | [] => .nil
  | (n, ⟨_, m⟩) :: l => .cons n m (toChildren l)

mutual

/-- A module of a design with bundle types `bundles`, in a module whose
ports and derived resets are `P` (its reset namespace, `Body.resetSpace`),
the derived resets being those named `dnames` (the leaf convention: a
register, a memory, an extern and a level name `P`'s ports; a sub-module
is connected to them). A register's reset and an extern's are a reset port
or a derived reset of the module; a level is of a reset port, but for a
level named by a path, a flattening's, which may be of a derived reset. -/
def elabModule (P : Interface) (dnames : List String) (bundles : List Surface.Bundle)
    (images : Images) : Surface.Module → M (Σ I, Tuna.Module I)
  | .reg pos name ty clk init rst => do
    let v ← litBits s!"the initial value of {name}" ty.width init
    if let some x := rst then
      if (P.resetPort? x).isNone then
        fail pos s!"{x} is not a reset of this module; {inScope "reset" (P.resets.map (·.name))}"
    return ⟨_, .reg { ty := .bits ty.width, clock := clk, reset := rst, init := v }⟩
  | .mem pos name a d clk init => do
    -- Only memories that the backends and the printer support
    -- (`Mem.unsupported?`), so that a design file always compiles and
    -- prints exactly.
    if let some why := Mem.unsupported? name a then fail pos why
    let f ← match init with
      | .all l => do
        let v ← litBits s!"the initial contents of {name}" d l
        pure fun (_ : BitVec a) => v
      | .entries pos ls => do
        if 2 ^ a < ls.length then
          fail pos s!"{name} has {2 ^ a} entries, and {ls.length} initial values are given"
        let vs ← ls.mapM (litBits s!"an initial entry of {name}" d)
        let arr := vs.toArray
        pure fun (x : BitVec a) => arr.getD x.toNat 0
      | .sparse dl es => do
        let dv ← litBits s!"the initial contents of {name}" d dl
        let mut arr := Array.replicate (2 ^ a) dv
        let mut given := Array.replicate (2 ^ a) false
        for (p, k, l) in es do
          if 2 ^ a ≤ k then
            fail p s!"{name} has {2 ^ a} entries, and {k} is not the address of one"
          if given[k]! then fail p s!"the entry at {k} of {name} is given twice"
          given := given.set! k true
          arr := arr.set! k (← litBits s!"an initial entry of {name}" d l)
        let contents := arr
        pure fun (x : BitVec a) => contents.getD x.toNat dv
      | .file pos path => do
        let img ← readImage images pos path a d
        let mut arr := Array.replicate (2 ^ a) (0 : BitVec d)
        for (k, v) in img do arr := arr.set! k (BitVec.ofNat d v)
        let contents := arr
        pure fun (x : BitVec a) => contents.getD x.toNat 0
    return ⟨_, .mem { addr := a, data := d, clock := clk, init := f }⟩
  | .extern _ name ext si b args => do
    let (clocks, resets) ← externPorts P name b
    let I0 ← elabIface [] si
    let I : Interface := { I0 with clocks, resets }
    noDups "the argument" (args.map fun (p, k, _) => (p, k))
    let args ← args.mapM fun (_, k, a) => do
      match a with
      | .nat _ n => pure (k, ExternArg.nat n)
      | .image p init =>
        -- An image is read for the widths of the memory the extern keeps.
        match Externs.imageWidths? ext I with
        | some (aw, dw) => pure (k, ExternArg.image (← elabImage images name aw dw init))
        | none =>
          fail p (s!"{name} = {ext} takes no image: the library has no extern {ext} " ++
            "with this interface that keeps a memory")
    return ⟨I, .extern ext I args⟩
  | .rst pos name rs => do
    -- A level named by a path is a flattening's (`Design.flatten`): a
    -- sub-module's level of a port bound to a derived reset, which is the
    -- derived reset's, hoisted. One a module writes of its own is of a port.
    let flattened := name.contains '.'
    if dnames.contains rs && !flattened then
      fail pos (s!"{rs} is a derived reset of this module; a level is of a reset port; " ++
        "read its condition")
    let ports := if flattened then P.resets else P.resets.filter fun r => !dnames.contains r.name
    let r ← match ports.find? (·.name == rs) with
      | some r => pure r
      | none => fail pos s!"unknown reset {rs}; {inScope "reset" (ports.map (·.name))}"
    return ⟨_, .rst rs r.clock⟩
  | .node pos _ ps si _ children rules methods scheds ds =>
    elabNode bundles images pos ps si children rules methods scheds ds
termination_by m => (sizeOf m, 1)

/-- A module with its ports `ps` and interface `si`, its instances
connected to its ports and its derived resets. A derived reset is named
once among the module's ports and derived resets and is on one of its
clock ports; its condition is a method body without an argument, of type
`bool`, over the module's instances. -/
def elabNode (bundles : List Surface.Bundle) (images : Images) (pos : Pos)
    (ps : List Surface.Port) (si : Surface.Iface) (children : List Surface.Module)
    (rules : List Surface.Rule) (methods : List Surface.Method) (scheds : List Surface.Schedule)
    (derived : List Surface.DerivedReset) :
    M (Σ I, Tuna.Module I) := do
  let I ← elabIface ps si
  -- The derived resets' names and clocks, before the instances, which may
  -- name them, and their conditions after, which read the instances.
  let P ← derivedSpace ps I derived
  let kids ← elabChildren P (derived.map (·.name)) bundles images children
  noDups "instance" (children.map fun c => (c.pos, c.name))
  let S : Scope := (kids.map fun c => (c.1, c.2.2)).map fun c => (c.1, c.2.1)
  let info : Info :=
    { mems := children.map fun
        | .mem .. => true
        | _ => false,
      bundles,
      rets := children.map fun c => (c.name, surfaceRets c) }
  noDups "rule" (rules.map fun r => (r.pos, r.name))
  let rs ← rules.mapM fun r => do
    let b ← elabExpr S info [] [] r.body (some .unit)
    let b ← checkTy r.body.pos s!"the body of rule {r.name}" b .unit
    pure ({ name := r.name, clock := r.clock, body := b } : Rule S)
  noDups "method" (methods.map fun m => (m.pos, m.name))
  for m in methods do
    if !(methodNames I).contains m.name then
      fail m.pos s!"method {m.name} is not in the module's interface"
  let sigPos (n : String) : Pos :=
    ((si.values.find? (·.name == n)).map (·.pos) <|>
      (si.actions.find? (·.name == n)).map (·.pos)).getD pos
  let argTy (n : String) : Option SType :=
    ((si.values.find? (·.name == n)).map (·.arg)) <|> (si.actions.find? (·.name == n)).map (·.arg)
  let vb ← elabValueBodies S info sigPos argTy methods I.values
  let ab ← elabActionBodies S info sigPos argTy methods I.actions
  noDups "the schedule of clock" (scheds.map fun s => (s.pos, s.clock))
  let table ← scheds.mapM fun s => do
    if !I.clocks.contains s.clock then
      fail s.pos s!"a schedule for clock {s.clock}, which is not a clock of this module"
    pure (s.clock, ← s.items.mapM (elabSchedItem (I := I) rs))
  let ds ← derived.mapM fun d => do
    let b ← elabExpr S info [] [] d.body (some .bool)
    let b ← checkTy d.body.pos s!"the condition of the derived reset {d.name}" b .bool
    pure ({ name := d.name, clock := d.clock, kind := d.kind, polarity := d.polarity, cond := b } :
      DerivedReset S)
  let binds := kids.map (·.2.1)
  let body : Body S :=
    { iface := I, rules := rs, values := vb.get, actions := ab.get,
      schedule := Body.perClock table, binds := fun j => binds.getD j.val .id, derived := ds }
  return ⟨body.iface, .node body (toChildren (kids.map fun c => (c.1, c.2.2))).get⟩
termination_by (sizeOf children, 2)

/-- The children of a node whose reset namespace is `P`, its derived
resets those named `dnames`, in order, with their names and bindings: a
sub-module's as its binding says (`nodeBinding`), a leaf's `Binding.id`,
since a leaf names `P`'s ports. -/
def elabChildren (P : Interface) (dnames : List String) (bundles : List Surface.Bundle)
    (images : Images) :
    List Surface.Module → M (List (String × Tuna.Binding × Σ I, Tuna.Module I))
  | [] => .ok []
  | m :: ms => do
    let σ ← match m with
      | .node pos name ps _ b .. => nodeBinding P pos name ps b
      | _ => pure .id
    let k ← elabModule P dnames bundles images m
    return (m.name, σ, k) :: (← elabChildren P dnames bundles images ms)
termination_by ms => (sizeOf ms, 0)

end

/-- A design, with the image files it names. Its top module is a module,
as the parser makes sure, whose ports are the design's. -/
def elabDesign (d : Surface.Design) (images : Images := []) : M Design := do
  match d.top with
  | .node pos _ ps si _ children rules methods scheds derived =>
    let ⟨I, top⟩ ← elabNode d.bundles images pos ps si children rules methods scheds derived
    return { name := d.name, iface := I, top }
  | m => fail m.pos "the top module is a module"

end Elab

/-- Parses and elaborates a design written in the concrete syntax, with
the contents of the image files it names (`Elab.Images`). -/
def Design.parse (src : String) (images : Elab.Images := []) : Except Surface.Error Design := do
  Elab.elabDesign (← Parse.design src) images

end Tuna
