-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Parse
public import Tuna.Syntax

/-!
# Elaboration

From the surface syntax (`Tuna.Surface`) to the typed IR (`Tuna.Syntax`):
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
  `abort`, only check; `(e : bits n)` gives a type where none is known.
  Operators fix the result types as `Tuna.Prims` does, and every mismatch
  is reported with both types.
- **Calls.** `q.m` and `q.m()` pass unit's value; `q.m(a, d)` passes
  `a ++ d`, the two widths summing to the argument's, which is how a
  memory's write takes its address and data (`Mem.iface`).
- **Modules.** Every method of the interface has one body and every body
  a method; a schedule is per clock, on a clock the design declares, and
  becomes `Body.perClock`. Names are unique where they are looked up: the
  instances of a module, its rules, its interface's methods, the design's
  clocks and resets. What is a well-formedness question rather than a
  typing one (clocks of rules and methods, what a schedule leaves out) is
  left to `Design.problems`.
- **Memories.** The initial contents are one value for every entry, the
  entries from address 0, the rest holding 0, or one value for every entry
  but those given by address, each given once. A memory larger than the
  backends support (`Mem.unsupported?`) is an error, with their message.
-/

@[expose] public section

namespace Tuna.Elab

open Surface (Pos Error)

/-- Elaboration: a result or an error at a position. -/
abbrev M := Except Error

/-- Fails at `pos`. -/
def fail {α : Type} (pos : Pos) (msg : String) : M α := .error ⟨pos, msg⟩

/-- A type as the concrete syntax writes it, for messages. -/
def tyName (τ : Ty) : String := if τ.width = 0 then "unit" else s!"bits {τ.width}"

/-! ## Actions -/

/-- Whether the action has a type of its own, without one from its
position: everything but `abort`, a literal without a width, operations
whose operands have none, and statements that end in one. It decides
which operand of an operator, and which branch of an `if`, is elaborated
first, to give the other its type. `Action.synth` in `Tuna.Pretty` is its
counterpart, which decides where the printer writes a type. -/
def synth : Surface.Expr → Bool
  | .lit l => l.width.isSome
  | .abort _ => false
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
  else fail pos s!"type mismatch in {what}: expected {tyName τ}, found {tyName r.1}"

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

/-- `a, b and c`, for messages. -/
def listing : List String → String
  | [] => "none"
  | [x] => x
  | xs => ", ".intercalate xs.dropLast ++ " and " ++ xs.getLast!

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

/-- A literal, at the width it has or else at the width of `exp`. -/
def elabLit {S : Scope} {Γ : Ctx} (l : Surface.Lit) (exp : Option Ty) :
    M (Σ τ, Action S Γ τ) :=
  match l.width <|> exp.map (·.width) with
  | none =>
    fail l.pos s!"the width of {l.value} is not known here; give it one, {l.value}#w"
  | some w =>
    if l.value < 2 ^ w then .ok ⟨.bits w, .const (BitVec.ofNat w l.value)⟩
    else fail l.pos s!"{l.value} does not fit in {w} bits"

/-- The binary operators whose operands have one type, which is the
result's for the arithmetic ones (`arith`). -/
def sameWidth : Surface.Binop → Bool
  | .and | .or | .xor | .add | .sub | .mul | .eq | .ult | .ule | .slt | .sle => true
  | _ => false

/-- The arithmetic and bitwise operators, whose result has their operands'
type. -/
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

/-- An action of the module whose scope is `S` (`mems` says which of its
instances are memories), in the context `Γ`, whose variables are called
`names`, against the type `exp` if there is one. The result's type is
`exp`'s whenever that is given and the action has no type of its own;
otherwise the caller compares the two (`checkTy`). -/
def elabExpr (S : Scope) (mems : List Bool) :
    (Γ : Ctx) → List String → Surface.Expr → Option Ty → M (Σ τ, Action S Γ τ)
  | _, _, .lit l, exp => elabLit l exp
  | Γ, names, .var pos x, _ =>
    match names.idxOf? x with
    | none => fail pos s!"unknown variable {x}"
    | some k =>
      match lookupVar Γ k with
      | some ⟨τ, v⟩ => .ok ⟨τ, .var v⟩
      | none => fail pos s!"unknown variable {x}"
  | _, _, .abort pos, exp =>
    match exp with
    | some τ => .ok ⟨τ, .abort⟩
    | none => fail pos "the type of `abort` is not known here; give it one, `(abort : bits n)`"
  | Γ, names, .let_ _ x e body, exp => do
    let ⟨σ, e'⟩ ← elabExpr S mems Γ names e none
    let ⟨τ, b'⟩ ← elabExpr S mems ((x, σ) :: Γ) (x :: names) body exp
    return ⟨τ, .let_ x e' b'⟩
  | Γ, names, .seq _ a b, exp => do
    let a' ← checkTy a.pos "a statement before `;`" (← elabExpr S mems Γ names a (some .unit)) .unit
    let ⟨τ, b'⟩ ← elabExpr S mems Γ names b exp
    return ⟨τ, .seq a' b'⟩
  | Γ, names, .ite _ c t e, exp => do
    let c' ← checkTy c.pos "the condition" (← elabExpr S mems Γ names c (some .bool)) .bool
    match exp with
    | some τ =>
      let t' ← checkTy t.pos "the `then` branch" (← elabExpr S mems Γ names t (some τ)) τ
      let e' ← checkTy e.pos "the `else` branch" (← elabExpr S mems Γ names e (some τ)) τ
      return ⟨τ, .ite c' t' e'⟩
    | none =>
      if synth t || !synth e then
        let ⟨τ, t'⟩ ← elabExpr S mems Γ names t none
        let e' ← checkTy e.pos "the `else` branch" (← elabExpr S mems Γ names e (some τ)) τ
        return ⟨τ, .ite c' t' e'⟩
      else
        let ⟨τ, e'⟩ ← elabExpr S mems Γ names e none
        let t' ← checkTy t.pos "the `then` branch" (← elabExpr S mems Γ names t (some τ)) τ
        return ⟨τ, .ite c' t' e'⟩
  | Γ, names, .unop _ op a, _ => do
    let ⟨σ, a'⟩ ← elabExpr S mems Γ names a none
    match op with
    | .not => return ⟨.bits σ.width, .unop (Unop.not (σ := .bits σ.width)) a'⟩
    | .zext w => return ⟨.bits w, .unop (Unop.zext (σ := .bits σ.width) w) a'⟩
    | .sext w => return ⟨.bits w, .unop (Unop.sext (σ := .bits σ.width) w) a'⟩
    | .slice lo len => return ⟨.bits len, .unop (Unop.slice (σ := .bits σ.width) lo len) a'⟩
    | .repeat k => return ⟨.bits (σ.width * k), .unop (Unop.repeat (σ := .bits σ.width) k) a'⟩
  | Γ, names, .binop pos op a b, exp => do
    let what := s!"the operands of `{op.symbol}`"
    if sameWidth op then
      if synth a then
        let ⟨σ, a'⟩ ← elabExpr S mems Γ names a none
        let b' ← checkTy b.pos what (← elabExpr S mems Γ names b (some σ)) σ
        return mkSame σ a' b' op
      else if synth b then
        let ⟨σ, b'⟩ ← elabExpr S mems Γ names b none
        let a' ← checkTy a.pos what (← elabExpr S mems Γ names a (some σ)) σ
        return mkSame σ a' b' op
      else
        match exp, arith op with
        | some τ, true =>
          let a' ← checkTy a.pos what (← elabExpr S mems Γ names a (some τ)) τ
          let b' ← checkTy b.pos what (← elabExpr S mems Γ names b (some τ)) τ
          return mkSame τ a' b' op
        | _, _ =>
          fail pos s!"the width of {what} is not known here; give one of them a width"
    else
      -- A shift's first operand has the result's type, which may be known.
      let ar : Σ τ, Action S Γ τ ←
        match exp, synth a, op with
        | some τ, false, .shl | some τ, false, .lshr | some τ, false, .ashr => do
          pure ⟨τ, ← checkTy a.pos what (← elabExpr S mems Γ names a (some τ)) τ⟩
        | _, _, _ => elabExpr S mems Γ names a none
      let ⟨σ₁, a'⟩ := ar
      let ⟨σ₂, b'⟩ ← elabExpr S mems Γ names b none
      return mkOther σ₁ σ₂ a' b' op
  | _, _, .call pos inst meth, _ => do
    let ⟨i, m⟩ ← resolve S pos inst meth
    if m.arg.width ≠ 0 then fail pos s!"{inst}.{meth} takes an argument, of type {tyName m.arg}"
    mkCall pos s!"the argument of {inst}.{meth}" i m ⟨.unit, .const 0#0⟩
  | Γ, names, .call1 pos inst meth a, _ => do
    let ⟨i, m⟩ ← resolve S pos inst meth
    mkCall a.pos s!"the argument of {inst}.{meth}" i m (← elabExpr S mems Γ names a (some m.arg))
  | Γ, names, .call2 pos inst meth hi lo, _ => do
    let ⟨i, m⟩ ← resolve S pos inst meth
    let w := m.arg.width
    let what := s!"the arguments of {inst}.{meth}"
    let args : M ((Σ τ, Action S Γ τ) × (Σ τ, Action S Γ τ)) := do
      if synth hi then
        let h ← elabExpr S mems Γ names hi none
        if w < h.1.width then
          fail hi.pos s!"{what} have {w} bits together, and the first alone has {h.1.width}"
        let τ := Ty.bits (w - h.1.width)
        pure (h, ⟨τ, ← checkTy lo.pos what (← elabExpr S mems Γ names lo (some τ)) τ⟩)
      else if synth lo then
        let l ← elabExpr S mems Γ names lo none
        if w < l.1.width then
          fail lo.pos s!"{what} have {w} bits together, and the second alone has {l.1.width}"
        let τ := Ty.bits (w - l.1.width)
        pure (⟨τ, ← checkTy hi.pos what (← elabExpr S mems Γ names hi (some τ)) τ⟩, l)
      else if mems[i.val]?.getD false then
        -- A memory's write: an address and an entry, the types of its read.
        let τa := S.valueArg i.val 0
        let τd := S.valueRet i.val 0
        let h ← checkTy hi.pos what (← elabExpr S mems Γ names hi (some τa)) τa
        let l ← checkTy lo.pos what (← elabExpr S mems Γ names lo (some τd)) τd
        pure (⟨τa, h⟩, ⟨τd, l⟩)
      else fail pos s!"the widths of {what} are not known here; give one of them a width"
    let (⟨σ₁, h⟩, ⟨σ₂, l⟩) ← args
    mkCall pos what i m
      ⟨_, .binop (Binop.concat (σ₁ := .bits σ₁.width) (σ₂ := .bits σ₂.width)) h l⟩
  | Γ, names, .ascribe _ e w, _ => do
    let e' ← checkTy e.pos "the action ascribed" (← elabExpr S mems Γ names e (some (.bits w)))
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
      fail l.pos s!"type mismatch in {what}: expected {tyName (.bits w)}, found {tyName (.bits w')}"
  if l.value < 2 ^ w then return BitVec.ofNat w l.value
  else fail l.pos s!"{l.value} does not fit in {w} bits"

/-- An interface, whose methods have distinct names. -/
def elabIface (si : Surface.Iface) : M Interface := do
  noDups "method" (si.values.map (fun v => (v.pos, v.name)) ++ si.actions.map fun a => (a.pos, a.name))
  return ⟨si.values.map fun v => ⟨v.name, .bits v.arg, .bits v.ret, v.clock⟩,
    si.actions.map fun a => ⟨a.name, .bits a.arg, a.clock⟩⟩

/-- The body of every value method of `vs`, from the method declarations
`ms`; `pos` says where a method is declared, for one without a body. -/
def elabValueBodies (S : Scope) (mems : List Bool) (pos : String → Pos)
    (ms : List Surface.Method) : (vs : List ValueSig) → M (ValueBodies S vs)
  | [] => .ok .nil
  | v :: vs => do
    let some m := ms.find? (·.name == v.name)
      | fail (pos v.name)
          s!"value method {v.name} has no body; write it as `method {v.name}(arg) = ...`"
    let b ← elabExpr S mems [("arg", v.arg)] [m.param] m.body (some v.ret)
    let b ← checkTy m.body.pos s!"the body of {v.name}" b v.ret
    return .cons b (← elabValueBodies S mems pos ms vs)

/-- The body of every action method of `as`; see `elabValueBodies`. -/
def elabActionBodies (S : Scope) (mems : List Bool) (pos : String → Pos)
    (ms : List Surface.Method) : (as : List ActionSig) → M (ActionBodies S as)
  | [] => .ok .nil
  | a :: as => do
    let some m := ms.find? (·.name == a.name)
      | fail (pos a.name)
          s!"action method {a.name} has no body; write it as `method {a.name}(arg) = ...`"
    let b ← elabExpr S mems [("arg", a.arg)] [m.param] m.body (some .unit)
    let b ← checkTy m.body.pos s!"the body of {a.name}" b .unit
    return .cons b (← elabActionBodies S mems pos ms as)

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

/-- The children of a node, from the list of them with their names. -/
def toChildren : (l : List (String × Σ I, Tuna.Module I)) → Children (l.map fun c => (c.1, c.2.1))
  | [] => .nil
  | (n, ⟨_, m⟩) :: l => .cons n m (toChildren l)

mutual

/-- A module of a design whose clocks are `clocks`. -/
def elabModule (clocks : List String) : Surface.Module → M (Σ I, Tuna.Module I)
  | .reg _ name w clk init rst => do
    let v ← litBits s!"the initial value of {name}" w init
    return ⟨_, .reg { ty := .bits w, clock := clk, reset := rst, init := v }⟩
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
    return ⟨_, .mem { addr := a, data := d, clock := clk, init := f }⟩
  | .extern _ _ ext si => do
    let I ← elabIface si
    return ⟨I, .extern ext I⟩
  | .node pos _ si children rules methods scheds => do
    let kids ← elabChildren clocks children
    noDups "instance" (children.map fun c => (c.pos, c.name))
    let S : Scope := kids.map fun c => (c.1, c.2.1)
    let mems := children.map fun
      | .mem .. => true
      | _ => false
    let I ← elabIface si
    noDups "rule" (rules.map fun r => (r.pos, r.name))
    let rs ← rules.mapM fun r => do
      let b ← elabExpr S mems [] [] r.body (some .unit)
      let b ← checkTy r.body.pos s!"the body of rule {r.name}" b .unit
      pure ({ name := r.name, clock := r.clock, body := b } : Rule S)
    noDups "method" (methods.map fun m => (m.pos, m.name))
    for m in methods do
      if !(methodNames I).contains m.name then
        fail m.pos s!"method {m.name} is not in the module's interface"
    let sigPos (n : String) : Pos :=
      ((si.values.find? (·.name == n)).map (·.pos) <|>
        (si.actions.find? (·.name == n)).map (·.pos)).getD pos
    let vb ← elabValueBodies S mems sigPos methods I.values
    let ab ← elabActionBodies S mems sigPos methods I.actions
    noDups "the schedule of clock" (scheds.map fun s => (s.pos, s.clock))
    let table ← scheds.mapM fun s => do
      if !clocks.contains s.clock then
        fail s.pos s!"a schedule for clock {s.clock}, which the design does not declare"
      pure (s.clock, ← s.items.mapM (elabSchedItem (I := I) rs))
    let body : Body S :=
      { iface := I, rules := rs, values := vb.get, actions := ab.get,
        schedule := Body.perClock table }
    return ⟨body.iface, .node body (toChildren kids).get⟩

/-- The children of a node, in order, with their names. -/
def elabChildren (clocks : List String) :
    List Surface.Module → M (List (String × Σ I, Tuna.Module I))
  | [] => .ok []
  | m :: ms => do
    let k ← elabModule clocks m
    return (m.name, k) :: (← elabChildren clocks ms)

end

/-- A design. Its top module is a module, as the parser makes sure. -/
def elabDesign (d : Surface.Design) : M Design := do
  noDups "clock" (d.clocks.map fun c => (c.pos, c.name))
  noDups "reset" (d.resets.map fun r => (r.pos, r.name))
  let clocks := d.clocks.map (·.name)
  let ⟨I, top⟩ ← elabModule clocks d.top
  return { name := d.name, clocks, resets := d.resets.map fun r => ⟨r.name, r.clock, r.kind⟩,
           iface := I, top }

end Elab

/-- Parses and elaborates a design written in the concrete syntax. -/
def Design.parse (src : String) : Except Surface.Error Design := do
  Elab.elabDesign (← Parse.design src)

end Tuna
