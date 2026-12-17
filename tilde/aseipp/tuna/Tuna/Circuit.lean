-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Flat

/-!
# Circuits

The target language of the compiler (`Tuna.Compile`), Kôika's minimal RTL
(§6.1) with Tuna's operators as gates: a combinational circuit computing a
value of a Tuna type from the beginning-of-cycle state of the leaves of a
flat module's scope `S`, from the inputs of the design's interface `I`,
and from the values of the cycle's log after the previous item of the
schedule. A circuit is a tree, intrinsically typed as actions are, so its
denotation (`Circuit.eval`) is a total function, structural like the cycle
semantics it is compared with.

What a circuit can read:

- `leafValue j m arg`: value method `m` of leaf `j` on the leaf's
  beginning-of-cycle state, `R[r]` for a register, `R[a]` for a memory,
  the oracle for an extern (`Leaf.value`);
- `leafReady j m arg`: whether action method `m` of leaf `j` accepts `arg`
  in that state, always for registers and memories (`Leaf.ready`);
- the environment of the tick (`TickEnv`): the argument of each top-level
  value method (`inputArg`), whether each action method is called and with
  what (`inputEn`, `inputActArg`), and whether each reset is asserted
  (`inputReset`);
- a wire of the log the previous item of the schedule left (`prevRd`,
  `prevWr`, `prevData`), whose values `eval` takes as an argument
  (`LogVals`): the compiler names the log after each item, so that the
  next item reads it by name instead of copying its circuits.

Sharing within an item is implicit, as in Kôika's Coq development: as a
value, a circuit used twice is two copies of the tree. The program shares
them in memory, and the Verilog emitter (`Tuna.Verilog`) hash-conses them
back into one netlist node; `eval` walks each copy. Sharing between items
is explicit: an item's circuits read the previous item's log through its
names, and evaluating the items in order (`Compiled.step`) evaluates each
log once.

The compiler builds its Boolean glue with smart constructors (`notS`,
`andS`, `orS`, `impliesS`, `muxS`, `muxB`) that perform the constant
propagation and the multiplexer simplifications of Kôika §6.4, so that
the read/write-set tracking of rules whose footprint is known statically
folds away. Each is proved to evaluate as the plain constructor it
replaces, so a proof about the compiler can rewrite them away first.
Equality of circuits is decidable (`Circuit.beq`, sound by `eq_of_beq`),
which is what lets `Mux(c, x, x) → x` and the nested rules fire.
-/

@[expose] public section

namespace Tuna

/-! ## Tables

The logs the compiler threads, and their values, are tables, data rather
than functions: a function built from older functions (as `fun j => mux c
(A j) (B j)`) recomputes them at every lookup, exponentially many times in
the number of steps that built it, and its circuits come out as fresh
copies that no longer share their subcircuits. A table is computed once,
and is read as the function it tabulates (`Table.get`, also a coercion),
so the compiler reads `L j` and `ℓ.rd m` as the semantics reads its
logs. -/

/-- A value of `β a` for each `a` of a list, as data. -/
inductive Table {α : Type} (β : α → Type) : List α → Type
  | nil : Table β []
  | cons {a : α} {as : List α} (x : β a) (xs : Table β as) : Table β (a :: as)

namespace Table

variable {α : Type} {β : α → Type}

/-- The entry at position `i`. -/
def get : {as : List α} → Table β as → (i : Fin as.length) → β as[i]
  | _ :: _, cons x _, ⟨0, _⟩ => x
  | _ :: _, cons _ xs, ⟨i + 1, h⟩ => xs.get ⟨i, Nat.lt_of_succ_lt_succ h⟩

instance {as : List α} : CoeFun (Table β as) (fun _ => (i : Fin as.length) → β as[i]) := ⟨get⟩

/-- The table of `f`. -/
def ofFn : {as : List α} → ((i : Fin as.length) → β as[i]) → Table β as
  | [], _ => nil
  | _ :: _, f => cons (f ⟨0, Nat.zero_lt_succ _⟩) (ofFn fun i => f i.succ)

/-- The table with the entry at `i` replaced by `v`. -/
def set {as : List α} (t : Table β as) (i : Fin as.length) (v : β as[i]) : Table β as :=
  ofFn (updateAt t.get i v)

/-- `f` applied to every entry, in one pass. -/
def map {γ : α → Type} (f : {a : α} → β a → γ a) : {as : List α} → Table β as → Table γ as
  | _, nil => nil
  | _, cons x xs => cons (f x) (map f xs)

@[simp] theorem get_ofFn : {as : List α} → (f : (i : Fin as.length) → β as[i]) →
    (ofFn f).get = f
  | [], _ => funext fun i => i.elim0
  | _ :: _, f => funext fun
    | ⟨0, _⟩ => rfl
    | ⟨i + 1, h⟩ => congrFun (get_ofFn (fun i => f i.succ)) ⟨i, Nat.lt_of_succ_lt_succ h⟩

@[simp] theorem get_set {as : List α} (t : Table β as) (i : Fin as.length) (v : β as[i]) :
    (t.set i v).get = updateAt t.get i v := by
  simp [set]

@[simp] theorem get_map {γ : α → Type} (f : {a : α} → β a → γ a) :
    {as : List α} → (t : Table β as) → (i : Fin as.length) → (t.map f).get i = f (t.get i)
  | _ :: _, cons _ _, ⟨0, _⟩ => rfl
  | _ :: _, cons _ xs, ⟨i + 1, h⟩ => get_map f xs ⟨i, Nat.lt_of_succ_lt_succ h⟩

end Table

/-! ## The values of a log -/

/-- The values of the log wires of one leaf with interface `J` after an
item of a schedule: for each value method whether it was called (`rd`),
for each action method whether it was called (`wr`) and with what
(`data`). What `LeafLog`'s circuits evaluate to. -/
structure LeafVals (J : Interface) where
  rd : Table (fun _ => Bool) J.values
  wr : Table (fun _ => Bool) J.actions
  data : Table (fun (sig : ActionSig) => sig.arg.denote) J.actions

/-- The values of the log wires of every leaf of the scope `S`: what the
`prev*` wires of a circuit read. -/
abbrev LogVals (S : Scope) : Type := Table (fun b => LeafVals b.2) S

/-- Nothing read or written: every value `0`. -/
def LogVals.empty {S : Scope} : LogVals S :=
  .ofFn fun _ => ⟨.ofFn fun _ => false, .ofFn fun _ => false, .ofFn fun _ => 0⟩

/-! ## Circuits -/

/-- A combinational circuit of type `τ` over the leaves of the scope `S`,
the inputs of the interface `I`, and the log wires of the previous item of
a schedule. -/
inductive Circuit (S : Scope) (I : Interface) : Ty → Type
  /-- A constant. -/
  | const {τ : Ty} (v : τ.denote) : Circuit S I τ
  /-- A unary gate: one of the IR's operators. -/
  | unop {σ τ : Ty} (op : Unop σ τ) (a : Circuit S I σ) : Circuit S I τ
  /-- A binary gate. -/
  | binop {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Circuit S I σ₁) (b : Circuit S I σ₂) :
      Circuit S I τ
  /-- `t` if `c` is `1#1`, else `e`. -/
  | mux {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) : Circuit S I τ
  /-- Value method `m` of leaf `j` on `arg`, on the leaf's beginning-of-cycle
  state. -/
  | leafValue (j : Fin S.length) (m : Fin S[j].2.values.length)
      (arg : Circuit S I S[j].2.values[m].arg) : Circuit S I S[j].2.values[m].ret
  /-- Whether action method `m` of leaf `j` accepts `arg` in the leaf's
  beginning-of-cycle state. -/
  | leafReady (j : Fin S.length) (m : Fin S[j].2.actions.length)
      (arg : Circuit S I S[j].2.actions[m].arg) : Circuit S I .bool
  /-- The environment's argument to top-level value method `m`. -/
  | inputArg (m : Fin I.values.length) : Circuit S I I.values[m].arg
  /-- Whether the environment calls top-level action method `m` this
  tick. -/
  | inputEn (m : Fin I.actions.length) : Circuit S I .bool
  /-- The environment's argument to top-level action method `m`, if it
  calls it (`0` otherwise). -/
  | inputActArg (m : Fin I.actions.length) : Circuit S I I.actions[m].arg
  /-- Whether the reset `rs` is asserted this tick. -/
  | inputReset (rs : String) : Circuit S I .bool
  /-- Whether the log the previous item of the schedule left records a call
  of value method `m` of leaf `j` (its `rd` wire). -/
  | prevRd (j : Fin S.length) (m : Fin S[j].2.values.length) : Circuit S I .bool
  /-- Whether that log records a call of action method `m` of leaf `j` (its
  `wr` wire). -/
  | prevWr (j : Fin S.length) (m : Fin S[j].2.actions.length) : Circuit S I .bool
  /-- The argument of that call, if any (its `data` wire). -/
  | prevData (j : Fin S.length) (m : Fin S[j].2.actions.length) :
      Circuit S I S[j].2.actions[m].arg

namespace Circuit

variable {S : Scope} {I : Interface}

/-! ## Denotation -/

/-- The value of a circuit, given the oracle `O`, the leaves of the scope,
their beginning-of-cycle state `R`, the environment `env` of the tick, the
resets asserted in it, and the values `vals` of the log wires of the
previous item of the schedule. An extern whose oracle fails reads as `0`
(`Leaf.value`). -/
def eval (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S) : {τ : Ty} → Circuit S I τ → τ.denote
  | _, const v => v
  | _, unop op a => op.eval (a.eval O leaves R env resets vals)
  | _, binop op a b =>
    op.eval (a.eval O leaves R env resets vals) (b.eval O leaves R env resets vals)
  | _, mux c t e =>
    if c.eval O leaves R env resets vals = 1#1 then t.eval O leaves R env resets vals
    else e.eval O leaves R env resets vals
  | _, leafValue j m arg => (leaves j).value O (R j) m (arg.eval O leaves R env resets vals)
  | _, leafReady j m arg =>
    BitVec.ofBool ((leaves j).ready O (R j) m (arg.eval O leaves R env resets vals))
  | _, inputArg m => env.values m
  | _, inputEn m => BitVec.ofBool (env.actions m).isSome
  | _, inputActArg m => (env.actions m).getD 0
  | _, inputReset rs => BitVec.ofBool (resets rs)
  | _, prevRd j m => BitVec.ofBool ((vals.get j).rd.get m)
  | _, prevWr j m => BitVec.ofBool ((vals.get j).wr.get m)
  | _, prevData j m => (vals.get j).data.get m

/-- The number of gates and inputs in the circuit, counting shared
subcircuits once per use. -/
def size : {τ : Ty} → Circuit S I τ → Nat
  | _, const _ => 1
  | _, unop _ a => a.size + 1
  | _, binop _ a b => a.size + b.size + 1
  | _, mux c t e => c.size + t.size + e.size + 1
  | _, leafValue _ _ arg => arg.size + 1
  | _, leafReady _ _ arg => arg.size + 1
  | _, inputArg _ => 1
  | _, inputEn _ => 1
  | _, inputActArg _ => 1
  | _, inputReset _ => 1
  | _, prevRd _ _ => 1
  | _, prevWr _ _ => 1
  | _, prevData _ _ => 1

/-! ## Boolean gates -/

/-- `¬a`. -/
def not (a : Circuit S I .bool) : Circuit S I .bool := unop .not a

/-- `a ∧ b`. -/
def and (a b : Circuit S I .bool) : Circuit S I .bool := binop .and a b

/-- `a ∨ b`. -/
def or (a b : Circuit S I .bool) : Circuit S I .bool := binop .or a b

/-- `a ⟹ b`, Kôika's `¬a ∨ b`. -/
def implies (a b : Circuit S I .bool) : Circuit S I .bool := or (not a) b

/-- The constant `1#1`. -/
abbrev one : Circuit S I .bool := const 1#1

/-- The constant `0#1`. -/
abbrev zero : Circuit S I .bool := const 0#1

/-! ## Structural equality

Two circuits are equal if they are built alike. The types of the two may
differ, since the operands of two gates of one type can have different
types; `eq_of_beq` says that `beq` only holds of equal types and equal
circuits. -/

/-- Structural equality of unary operators of possibly different types:
the same operator with the same parameters. -/
def _root_.Tuna.Unop.beq {σ τ σ' τ' : Ty} : Unop σ τ → Unop σ' τ' → Bool
  | .not, .not => true
  | .zext w, .zext w' => w == w'
  | .sext w, .sext w' => w == w'
  | .slice lo len, .slice lo' len' => lo == lo' && len == len'
  | .repeat k, .repeat k' => k == k'
  | _, _ => false

/-- A binary operator's position in the declaration of `Binop`. Its
operand types determine the rest, so it is all that `Binop.beq`
compares. -/
def _root_.Tuna.Binop.tag {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → Nat
  | .and => 0 | .or => 1 | .xor => 2 | .add => 3 | .sub => 4 | .mul => 5 | .shl => 6
  | .lshr => 7 | .ashr => 8 | .concat => 9 | .eq => 10 | .ult => 11 | .ule => 12
  | .slt => 13 | .sle => 14 | .sel => 15

/-- Structural equality of binary operators: the same operator. -/
def _root_.Tuna.Binop.beq {σ₁ σ₂ τ σ₁' σ₂' τ' : Ty} (op : Binop σ₁ σ₂ τ)
    (op' : Binop σ₁' σ₂' τ') : Bool :=
  op.tag == op'.tag

theorem _root_.Tuna.Unop.eq_of_beq {σ τ τ' : Ty} (op : Unop σ τ) (op' : Unop σ τ')
    (h : op.beq op' = true) : τ = τ' ∧ HEq op op' := by
  cases op <;> cases op' <;>
    simp only [Unop.beq, beq_iff_eq, Bool.and_eq_true, Bool.false_eq_true] at h <;>
    (try obtain ⟨rfl, rfl⟩ := h) <;> (try subst h) <;> exact ⟨rfl, HEq.rfl⟩

theorem _root_.Tuna.Binop.eq_of_beq {σ₁ σ₂ τ τ' : Ty} (op : Binop σ₁ σ₂ τ)
    (op' : Binop σ₁ σ₂ τ') (h : op.beq op' = true) : τ = τ' ∧ HEq op op' := by
  cases op <;> cases op' <;> simp_all [Binop.beq, Binop.tag]

/-- Whether two circuits, of possibly different types, are built alike. -/
def beq : {τ τ' : Ty} → Circuit S I τ → Circuit S I τ' → Bool
  | τ, τ', const v, b =>
    match b with
    | const v' => τ.width == τ'.width && v.toNat == v'.toNat
    | _ => false
  | _, _, unop op a, b =>
    match b with
    | unop op' a' => op.beq op' && a.beq a'
    | _ => false
  | _, _, binop op a₁ a₂, b =>
    match b with
    | binop op' b₁ b₂ => op.beq op' && a₁.beq b₁ && a₂.beq b₂
    | _ => false
  | _, _, mux c t e, b =>
    match b with
    | mux c' t' e' => c.beq c' && t.beq t' && e.beq e'
    | _ => false
  | _, _, leafValue j m a, b =>
    match b with
    | leafValue j' m' a' => j == j' && m.val == m'.val && a.beq a'
    | _ => false
  | _, _, leafReady j m a, b =>
    match b with
    | leafReady j' m' a' => j == j' && m.val == m'.val && a.beq a'
    | _ => false
  | _, _, inputArg m, b =>
    match b with
    | inputArg m' => m == m'
    | _ => false
  | _, _, inputEn m, b =>
    match b with
    | inputEn m' => m == m'
    | _ => false
  | _, _, inputActArg m, b =>
    match b with
    | inputActArg m' => m == m'
    | _ => false
  | _, _, inputReset rs, b =>
    match b with
    | inputReset rs' => rs == rs'
    | _ => false
  | _, _, prevRd j m, b =>
    match b with
    | prevRd j' m' => j == j' && m.val == m'.val
    | _ => false
  | _, _, prevWr j m, b =>
    match b with
    | prevWr j' m' => j == j' && m.val == m'.val
    | _ => false
  | _, _, prevData j m, b =>
    match b with
    | prevData j' m' => j == j' && m.val == m'.val
    | _ => false

/-- Two types of the same width are the same type. -/
theorem _root_.Tuna.Ty.eq_of_width_eq {τ τ' : Ty} (h : τ.width = τ'.width) : τ = τ' := by
  cases τ; cases τ'; simp_all

/-- `beq` is sound: circuits built alike have the same type and are
equal. -/
theorem eq_of_beq : {τ τ' : Ty} → (a : Circuit S I τ) → (b : Circuit S I τ') →
    a.beq b = true → τ = τ' ∧ HEq a b
  | τ, τ', const v, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i v'
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    obtain rfl := Ty.eq_of_width_eq h.1
    exact ⟨rfl, heq_of_eq (congrArg const (BitVec.eq_of_toNat_eq h.2))⟩
  | _, _, unop op a, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    -- `cases` puts the operator, whose type mentions the result type, last.
    rename_i a' op'
    simp only [Bool.and_eq_true] at h
    obtain ⟨rfl, ha⟩ := eq_of_beq a a' h.2
    cases ha
    obtain ⟨rfl, hop⟩ := Unop.eq_of_beq op op' h.1
    cases hop
    exact ⟨rfl, HEq.rfl⟩
  | _, _, binop op a₁ a₂, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i b₁ b₂ op'
    simp only [Bool.and_eq_true] at h
    obtain ⟨rfl, h₁⟩ := eq_of_beq a₁ b₁ h.1.2
    obtain ⟨rfl, h₂⟩ := eq_of_beq a₂ b₂ h.2
    cases h₁; cases h₂
    obtain ⟨rfl, hop⟩ := Binop.eq_of_beq op op' h.1.1
    cases hop
    exact ⟨rfl, HEq.rfl⟩
  | _, _, mux c t e, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i c' t' e'
    simp only [Bool.and_eq_true] at h
    obtain ⟨-, hc⟩ := eq_of_beq c c' h.1.1
    obtain ⟨rfl, ht⟩ := eq_of_beq t t' h.1.2
    obtain ⟨-, he⟩ := eq_of_beq e e' h.2
    cases hc; cases ht; cases he
    exact ⟨rfl, HEq.rfl⟩
  | _, _, leafValue j m a, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i j' m' a'
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨rfl, hm⟩, ha⟩ := h
    obtain rfl := Fin.ext hm
    obtain ⟨-, ha⟩ := eq_of_beq a a' ha
    cases ha
    exact ⟨rfl, HEq.rfl⟩
  | _, _, leafReady j m a, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i j' m' a'
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨rfl, hm⟩, ha⟩ := h
    obtain rfl := Fin.ext hm
    obtain ⟨-, ha⟩ := eq_of_beq a a' ha
    cases ha
    exact ⟨rfl, HEq.rfl⟩
  | _, _, inputArg m, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true, beq_iff_eq] at h
    subst h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, inputEn m, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true, beq_iff_eq] at h
    subst h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, inputActArg m, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true, beq_iff_eq] at h
    subst h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, inputReset rs, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true, beq_iff_eq] at h
    subst h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, prevRd j m, b, h | _, _, prevWr j m, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i j' m'
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, hm⟩ := h
    obtain rfl := Fin.ext hm
    exact ⟨rfl, HEq.rfl⟩
  | _, _, prevData j m, b, h => by
    cases b <;> simp only [beq, Bool.false_eq_true] at h
    rename_i j' m'
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, hm⟩ := h
    obtain rfl := Fin.ext hm
    exact ⟨rfl, HEq.rfl⟩

/-- `beq` at one type is equality. -/
theorem eq_of_beq' {τ : Ty} {a b : Circuit S I τ} (h : a.beq b = true) : a = b :=
  eq_of_heq (eq_of_beq a b h).2

theorem _root_.Tuna.Unop.beq_self {σ τ : Ty} (op : Unop σ τ) : op.beq op = true := by
  cases op <;> simp [Unop.beq]

/-- Every circuit is built like itself. -/
theorem beq_self : {τ : Ty} → (a : Circuit S I τ) → a.beq a = true
  | _, const _ => by simp [beq]
  | _, unop op a => by simp [beq, Unop.beq_self, beq_self a]
  | _, binop op a b => by simp [beq, Binop.beq, beq_self a, beq_self b]
  | _, mux c t e => by simp [beq, beq_self c, beq_self t, beq_self e]
  | _, leafValue _ _ a => by simp [beq, beq_self a]
  | _, leafReady _ _ a => by simp [beq, beq_self a]
  | _, inputArg _ => by simp [beq]
  | _, inputEn _ => by simp [beq]
  | _, inputActArg _ => by simp [beq]
  | _, inputReset _ => by simp [beq]
  | _, prevRd _ _ => by simp [beq]
  | _, prevWr _ _ => by simp [beq]
  | _, prevData _ _ => by simp [beq]

/-! ## Comparing shared circuits

A circuit is a tree, but the compiler shares its subcircuits in memory,
so that two circuits it compares (two wires of one log, or a wire and the
same wire one rule later) are mostly one object below their tops. `beq`
would visit a shared subcircuit once per path to it, exponentially many
times in the length of a schedule. The program compares circuits with
`fastBeq` instead, which is `beq` by its type but takes two subcircuits
that are one object in memory for equal at once (`withPtrEqDecEq`): it
walks two circuits only down to where they meet or differ. `decEq` also
compares the top levels of the two first (`shape`), which tells most
different circuits apart at once. -/

/-- A unary operator, as a hash: which one, and the start of a slice, which
its types do not give. -/
def _root_.Tuna.Unop.hash {σ τ : Ty} : Unop σ τ → UInt64
  | .not => 0
  | .zext _ => 1
  | .sext _ => 2
  | .slice lo _ => mixHash 3 (Hashable.hash lo)
  | .repeat _ => 4

/-- A hash of the top `d` levels of a circuit: its constructors, the widths
of its type and of its gates, its operators, constants, leaves, methods and
inputs. Equal circuits have equal shapes (`shape_eq_of_beq`), so two
circuits of different shapes differ. -/
def shape : Nat → {τ : Ty} → Circuit S I τ → UInt64
  | 0, _, _ => 0
  | d + 1, τ, c =>
    match c with
    | const v => mixHash 1 (Hashable.hash (τ.width, v.toNat))
    | unop op a => mixHash (mixHash 2 (mixHash op.hash (Hashable.hash τ.width))) (shape d a)
    | binop op a b =>
      mixHash (mixHash 3 (Hashable.hash (op.tag, τ.width))) (mixHash (shape d a) (shape d b))
    | mux c t e => mixHash (mixHash 4 (shape d c)) (mixHash (shape d t) (shape d e))
    | leafValue j m a => mixHash (mixHash 5 (Hashable.hash (j.val, m.val))) (shape d a)
    | leafReady j m a => mixHash (mixHash 6 (Hashable.hash (j.val, m.val))) (shape d a)
    | inputArg m => mixHash 7 (Hashable.hash m.val)
    | inputEn m => mixHash 8 (Hashable.hash m.val)
    | inputActArg m => mixHash 9 (Hashable.hash m.val)
    | inputReset rs => mixHash 10 (Hashable.hash rs)
    | prevRd j m => mixHash 11 (Hashable.hash (j.val, m.val))
    | prevWr j m => mixHash 12 (Hashable.hash (j.val, m.val))
    | prevData j m => mixHash 13 (Hashable.hash (j.val, m.val))

/-- Circuits built alike have equal shapes. -/
theorem shape_eq_of_beq {τ τ' : Ty} {a : Circuit S I τ} {b : Circuit S I τ'} (h : a.beq b = true)
    (d : Nat) : shape d a = shape d b := by
  obtain ⟨rfl, h⟩ := eq_of_beq a b h
  cases h
  rfl

/-- `beq` at one type is equality. -/
theorem beq_eq_true_iff {τ : Ty} {a b : Circuit S I τ} : a.beq b = true ↔ a = b :=
  ⟨eq_of_beq', fun e => e ▸ beq_self a⟩

/-- `k ()`, which is `a.beq b`, unless the top two levels of `a` and `b`
differ (`shape`): then `false` at once. -/
@[inline] def shapeBeq {τ τ' : Ty} (a : Circuit S I τ) (b : Circuit S I τ')
    (k : Unit → {r : Bool // r = a.beq b}) : {r : Bool // r = a.beq b} :=
  if hs : shape 2 a = shape 2 b then k ()
  else ⟨false, by
    cases h : a.beq b with
    | false => rfl
    | true => exact absurd (shape_eq_of_beq h 2) hs⟩

/-- `k ()`, unless `a` and `b` are one object in memory: then `true` at
once (`ptrEq`). Core asks each type for its own such function, since the
general `withPtrEq` was found unsound (`withPtrEqUnsafe`): pointer
equality sees only what the compiler stores, and the compiler erases
every field whose type is a type or a proposition, so two values that
differ only in erased fields can be one object. The condition core states
is that the type have no *non-subsingleton erased data*: whatever is
erased must come from a type with at most one element, such as a
proposition (all its proofs are equal) or `Unit`, so that an erased field
can never tell two values apart; a field of type `Prop` or `Type`, whose
elements `True` and `False`, or `Nat` and `Bool`, are erased alike yet
differ, breaks it. A circuit meets the condition: its erased components
are exactly the `isLt` proofs of its `Fin` positions, which are
propositions; its `Ty` arguments are data (a `Nat` width), stored like
its constants, operator parameters, strings and subcircuits; and `S` and
`I` are parameters, fixed by the one type the two circuits are compared
at. So two circuits at one address are equal, and answering `true` agrees
with `k ()`, which `h` says is `true` of equal circuits. -/
@[inline] unsafe def withPtrEqUnsafe {τ : Ty} (a b : Circuit S I τ) (k : Unit → Bool)
    (_h : a = b → k () = true) : Bool :=
  if ptrEq a b then true else k ()

/-- `withPtrEqUnsafe`, which is `k ()` to the logic. -/
@[implemented_by withPtrEqUnsafe]
def withPtrEq {τ : Ty} (a b : Circuit S I τ) (k : Unit → Bool) (_h : a = b → k () = true) :
    Bool :=
  k ()

/-- Whether `a = b`, by `k ()`, which computes `a.beq b`, unless `a` and
`b` are one object in memory: then at once (`withPtrEqDecEq`). -/
@[inline] def decEqBy {τ : Ty} (a b : Circuit S I τ) (k : Unit → {r : Bool // r = a.beq b}) :
    Decidable (a = b) :=
  withPtrEqDecEq withPtrEq (fun _ _ _ _ => rfl) a b fun _ =>
    decidable_of_iff ((k ()).1 = true) (by rw [(k ()).2]; exact beq_eq_true_iff)

/-- `k ()`, which is `a.beq b`, unless `a` and `b` have one type and are
one object in memory: then `true` at once (`decEqBy`). -/
@[inline] def withPtrBeq {τ τ' : Ty} (a : Circuit S I τ) (b : Circuit S I τ')
    (k : Unit → {r : Bool // r = a.beq b}) : {r : Bool // r = a.beq b} :=
  if h : τ = τ' then
    match τ', h, b, k with
    | _, rfl, b, k =>
      ⟨@decide (a = b) (decEqBy a b k), by
        rw [Bool.eq_iff_iff, @decide_eq_true_iff _ (decEqBy a b k), beq_eq_true_iff]⟩
  else k ()

/-- `p && q` from `p` and `q`, `q` computed only if `p` holds. -/
@[inline] def andBeq {p q : Bool} (x : {r : Bool // r = p}) (y : Unit → {r : Bool // r = q}) :
    {r : Bool // r = (p && q)} :=
  ⟨x.1 && (y ()).1, by rw [x.2, (y ()).2]⟩

/-- `beq` (by its type), comparing each pair of subcircuits by pointer
first (`withPtrBeq`), so that it never descends into one object. -/
def fastBeq : {τ τ' : Ty} → (a : Circuit S I τ) → (b : Circuit S I τ') → {r : Bool // r = a.beq b}
  | _, _, unop op a, unop op' a' =>
    andBeq ⟨op.beq op', rfl⟩ fun _ => withPtrBeq a a' fun _ => fastBeq a a'
  | _, _, binop op a₁ a₂, binop op' b₁ b₂ =>
    andBeq (andBeq ⟨op.beq op', rfl⟩ fun _ => withPtrBeq a₁ b₁ fun _ => fastBeq a₁ b₁)
      fun _ => withPtrBeq a₂ b₂ fun _ => fastBeq a₂ b₂
  | _, _, mux c t e, mux c' t' e' =>
    andBeq (andBeq (withPtrBeq c c' fun _ => fastBeq c c')
        fun _ => withPtrBeq t t' fun _ => fastBeq t t')
      fun _ => withPtrBeq e e' fun _ => fastBeq e e'
  | _, _, leafValue j m a, leafValue j' m' a' =>
    andBeq ⟨j == j' && m.val == m'.val, rfl⟩ fun _ => withPtrBeq a a' fun _ => fastBeq a a'
  | _, _, leafReady j m a, leafReady j' m' a' =>
    andBeq ⟨j == j' && m.val == m'.val, rfl⟩ fun _ => withPtrBeq a a' fun _ => fastBeq a a'
  -- No subcircuits, or different constructors: `beq` decides at the top.
  | _, _, a, b => ⟨a.beq b, rfl⟩

/-- Equality of circuits is decidable: at once if the two are one object
in memory (`decEqBy`) or if their top two levels differ (`shapeBeq`), and
otherwise by `beq` as `fastBeq` computes it. The smart constructors ask
this of a circuit and itself, of a circuit and another that shares most
of it (`Mux(fire, L ∨ ℓ, L)`), and seldom of two copies; the emitter
(`Tuna.Verilog`) of a circuit and those it has converted. Two circuits
that differ only deep down, or a circuit and a copy of it built apart,
are still walked as trees down to where they differ or meet. -/
instance decEq {τ : Ty} : DecidableEq (Circuit S I τ) := fun a b =>
  decEqBy a b fun _ => shapeBeq a b fun _ => fastBeq a b

/-! ## Views

What the smart constructors look for in their operands. Each is defined
at every type, so that a match on a circuit of a known type never has to
solve an equation between types. -/

/-- The value of a constant. -/
def isConst? : {τ : Ty} → Circuit S I τ → Option τ.denote
  | _, const v => some v
  | _, _ => none

/-- The operand of a complement. -/
def asNot? : {τ : Ty} → Circuit S I τ → Option (Circuit S I τ)
  | _, unop .not a => some a
  | _, _ => none

/-- The operands of a disjunction. -/
def asOr? : {τ : Ty} → Circuit S I τ → Option (Circuit S I τ × Circuit S I τ)
  | _, binop .or a b => some (a, b)
  | _, _ => none

/-- The condition and branches of a multiplexer. -/
def asMux? : {τ : Ty} → Circuit S I τ → Option (Circuit S I .bool × Circuit S I τ × Circuit S I τ)
  | _, mux c t e => some (c, t, e)
  | _, _ => none

/-- The reset tested by an input, if the circuit is one. -/
def asReset? : {τ : Ty} → Circuit S I τ → Option String
  | _, inputReset rs => some rs
  | _, _ => none

theorem eq_of_isConst? : {τ : Ty} → {a : Circuit S I τ} → {v : τ.denote} →
    a.isConst? = some v → a = const v
  | _, const _, _, h => by cases h; rfl
  | _, unop _ _, _, h | _, binop _ _ _, _, h | _, mux _ _ _, _, h | _, leafValue _ _ _, _, h
  | _, leafReady _ _ _, _, h | _, inputArg _, _, h | _, inputEn _, _, h
  | _, inputActArg _, _, h | _, inputReset _, _, h | _, prevRd _ _, _, h | _, prevWr _ _, _, h
  | _, prevData _ _, _, h => by cases h

theorem eq_of_asNot? : {τ : Ty} → {a b : Circuit S I τ} →
    a.asNot? = some b → a = unop (Unop.not (σ := .bits τ.width)) b
  | _, unop op _, _, h => by
    cases op <;> simp only [asNot?, reduceCtorEq, Option.some.injEq] at h
    cases h; rfl
  | _, const _, _, h | _, binop _ _ _, _, h | _, mux _ _ _, _, h | _, leafValue _ _ _, _, h
  | _, leafReady _ _ _, _, h | _, inputArg _, _, h | _, inputEn _, _, h
  | _, inputActArg _, _, h | _, inputReset _, _, h | _, prevRd _ _, _, h | _, prevWr _ _, _, h
  | _, prevData _ _, _, h => by cases h

theorem eq_of_asOr? : {τ : Ty} → {a b c : Circuit S I τ} →
    a.asOr? = some (b, c) → a = binop (Binop.or (σ := .bits τ.width)) b c
  | _, binop op _ _, _, _, h => by
    cases op <;> simp only [asOr?, reduceCtorEq, Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h; rfl
  | _, const _, _, _, h | _, unop _ _, _, _, h | _, mux _ _ _, _, _, h
  | _, leafValue _ _ _, _, _, h | _, leafReady _ _ _, _, _, h | _, inputArg _, _, _, h
  | _, inputEn _, _, _, h | _, inputActArg _, _, _, h | _, inputReset _, _, _, h
  | _, prevRd _ _, _, _, h | _, prevWr _ _, _, _, h | _, prevData _ _, _, _, h => by cases h

theorem eq_of_asMux? : {τ : Ty} → {a : Circuit S I τ} → {c : Circuit S I .bool} →
    {t e : Circuit S I τ} → a.asMux? = some (c, t, e) → a = mux c t e
  | _, mux _ _ _, _, _, _, h => by cases h; rfl
  | _, const _, _, _, _, h | _, unop _ _, _, _, _, h | _, binop _ _ _, _, _, _, h
  | _, leafValue _ _ _, _, _, _, h | _, leafReady _ _ _, _, _, _, h | _, inputArg _, _, _, _, h
  | _, inputEn _, _, _, _, h | _, inputActArg _, _, _, _, h | _, inputReset _, _, _, _, h
  | _, prevRd _ _, _, _, _, h | _, prevWr _ _, _, _, _, h | _, prevData _ _, _, _, _, h => by
    cases h

/-! ## Smart constructors (Kôika §6.4)

Each builds the same function as the gate it is named after, simplified
when an operand is a constant or the operands repeat. -/

/-- `¬a`, with `¬1 → 0`, `¬0 → 1` and `¬¬a → a`. -/
def notS (a : Circuit S I .bool) : Circuit S I .bool :=
  match a.isConst? with
  | some v => const (~~~v)
  | none =>
    match a.asNot? with
    | some b => b
    | none => not a

/-- `a ∧ b`, with `0 ∧ c → 0`, `c ∧ 0 → 0`, `1 ∧ c → c`, `c ∧ 1 → c`
and `c ∧ c → c`. -/
def andS (a b : Circuit S I .bool) : Circuit S I .bool :=
  match a.isConst?, b.isConst? with
  | some v, _ => if v = 1#1 then b else zero
  | none, some w => if w = 1#1 then a else zero
  | none, none => if a = b then a else and a b

/-- `a ∨ b`, with `1 ∨ c → 1`, `c ∨ 1 → 1`, `0 ∨ c → c`, `c ∨ 0 → c`
and `c ∨ c → c`. -/
def orS (a b : Circuit S I .bool) : Circuit S I .bool :=
  match a.isConst?, b.isConst? with
  | some v, _ => if v = 1#1 then one else b
  | none, some w => if w = 1#1 then one else a
  | none, none => if a = b then a else or a b

/-- `a ⟹ b`, as `¬a ∨ b` simplified. -/
def impliesS (a b : Circuit S I .bool) : Circuit S I .bool := orS (notS a) b

/-- The conjunction of `f x` for every `x` of `xs`, `1` if there is none. -/
def allS {α : Type} (xs : List α) (f : α → Circuit S I .bool) : Circuit S I .bool :=
  xs.foldr (fun x acc => andS (f x) acc) one

/-- The simplifications of `mux c (mux c' x₁ x₂) e`, Kôika's §6.4:
`Mux(c, Mux(c, x₁, x₂), y) → Mux(c, x₁, y)`,
`Mux(c, Mux(c', x, y), y) → Mux(c ∧ c', x, y)` and
`Mux(c, Mux(c', y, x), y) → Mux(c ∧ ¬c', x, y)`; `none` if none
applies. -/
def muxThenStep {τ : Ty} (c c' : Circuit S I .bool) (x₁ x₂ e : Circuit S I τ) :
    Option (Circuit S I τ) :=
  if c' = c then some (mux c x₁ e)
  else if x₂ = e then some (mux (andS c c') x₁ e)
  else if x₁ = e then some (mux (andS c (notS c')) x₂ e)
  else none

/-- The simplifications of `mux c t (mux c' y₁ y₂)`, Kôika's §6.4:
`Mux(c, x, Mux(c, y₁, y₂)) → Mux(c, x, y₂)`,
`Mux(c, x, Mux(c', x, y)) → Mux(c ∨ c', x, y)` and
`Mux(c, x, Mux(c', y, x)) → Mux(c ∨ ¬c', x, y)`; `none` if none
applies. -/
def muxElseStep {τ : Ty} (c c' : Circuit S I .bool) (t y₁ y₂ : Circuit S I τ) :
    Option (Circuit S I τ) :=
  if c' = c then some (mux c t y₂)
  else if y₁ = t then some (mux (orS c c') t y₂)
  else if y₂ = t then some (mux (orS c (notS c')) t y₁)
  else none

/-- The simplifications of `mux c t e` that hold at every type, Kôika's
§6.4 list, in the order they are tried; `none` if none applies:
`Mux(1, x, y) → x`, `Mux(0, x, y) → y`, `Mux(c, x, x) → x`, then those
of a multiplexer in the first branch (`muxThenStep`), then those of one
in the second (`muxElseStep`). -/
def muxStep {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) : Option (Circuit S I τ) :=
  match c.isConst? with
  | some v => some (if v = 1#1 then t else e)
  | none =>
    if t = e then some t
    else
      match t.asMux?, e.asMux? with
      | some (c', x₁, x₂), _ => muxThenStep c c' x₁ x₂ e
      | none, some (c', y₁, y₂) => muxElseStep c c' t y₁ y₂
      | none, none => none

/-- `mux c t e`, simplified by `muxStep`. -/
def muxS {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) : Circuit S I τ :=
  (muxStep c t e).getD (mux c t e)

/-- The simplifications of a Boolean `mux c t e` beyond `muxStep`'s:
`Mux(c, 1, x) → c ∨ x`, `Mux(c, x, 0) → c ∧ x`, `Mux(c, 0, x) → ¬c ∧ x`,
`Mux(c, x, 1) → ¬c ∨ x`, and `Mux(c, a ∨ b, a) → a ∨ (c ∧ b)`, which is
what the scheduler's `Mux(fire, L ∨ ℓ, L)` becomes. -/
def muxBoolStep (c t e : Circuit S I .bool) : Option (Circuit S I .bool) :=
  match t.isConst?, e.isConst? with
  | some v, _ => some (if v = 1#1 then orS c e else andS (notS c) e)
  | none, some w => some (if w = 1#1 then orS (notS c) t else andS c t)
  | none, none =>
    match t.asOr? with
    | some (a, b) => if a = e then some (orS a (andS c b)) else none
    | none => none

/-- A Boolean `mux c t e`, simplified by `muxStep` first (so a constant
condition or equal branches are taken care of), then by
`muxBoolStep`. -/
def muxB (c t e : Circuit S I .bool) : Circuit S I .bool :=
  match c.isConst? with
  | some _ => muxS c t e
  | none =>
    if t = e then t
    else ((muxBoolStep c t e).orElse fun _ => muxStep c t e).getD (mux c t e)

/-! ## The smart constructors evaluate as the gates they replace -/

section Lemmas

variable {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

/-- A Boolean is one of the two. -/
theorem bool_cases (x : BitVec 1) : x = 0#1 ∨ x = 1#1 := by
  have := x.isLt
  rcases x with ⟨⟨_ | _ | n, h⟩⟩
  · exact .inl rfl
  · exact .inr rfl
  · simp at this; omega

@[simp] theorem eval_const {τ : Ty} (v : τ.denote) :
    (const v : Circuit S I τ).eval O leaves R env resets vals = v := rfl

@[simp] theorem eval_mux {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (mux c t e).eval O leaves R env resets vals =
      if c.eval O leaves R env resets vals = 1#1 then t.eval O leaves R env resets vals
      else e.eval O leaves R env resets vals := rfl

@[simp] theorem eval_not (a : Circuit S I .bool) :
    (not a).eval O leaves R env resets vals = ~~~a.eval O leaves R env resets vals := rfl

@[simp] theorem eval_and (a b : Circuit S I .bool) :
    (and a b).eval O leaves R env resets vals =
      a.eval O leaves R env resets vals &&& b.eval O leaves R env resets vals := rfl

@[simp] theorem eval_or (a b : Circuit S I .bool) :
    (or a b).eval O leaves R env resets vals =
      a.eval O leaves R env resets vals ||| b.eval O leaves R env resets vals := rfl

@[simp] theorem eval_implies (a b : Circuit S I .bool) :
    (implies a b).eval O leaves R env resets vals =
      ~~~a.eval O leaves R env resets vals ||| b.eval O leaves R env resets vals := rfl

theorem eval_notS (a : Circuit S I .bool) :
    (notS a).eval O leaves R env resets vals = (not a).eval O leaves R env resets vals := by
  unfold notS
  split
  · rename_i h; rw [eq_of_isConst? h]; rfl
  · split
    · rename_i h; rw [eq_of_asNot? h]; simp [eval, Unop.eval]
    · rfl

theorem eval_andS (a b : Circuit S I .bool) :
    (andS a b).eval O leaves R env resets vals = (and a b).eval O leaves R env resets vals := by
  unfold andS
  split
  · rename_i v h
    rw [eq_of_isConst? h]
    rcases bool_cases v with rfl | rfl <;>
      rcases bool_cases (b.eval O leaves R env resets vals) with hb | hb <;> simp [hb]
  · rename_i w _ h
    rw [eq_of_isConst? h]
    rcases bool_cases w with rfl | rfl <;>
      rcases bool_cases (a.eval O leaves R env resets vals) with ha | ha <;> simp [ha]
  · split
    · rename_i h; rw [← h]; simp
    · rfl

theorem eval_orS (a b : Circuit S I .bool) :
    (orS a b).eval O leaves R env resets vals = (or a b).eval O leaves R env resets vals := by
  unfold orS
  split
  · rename_i v h
    rw [eq_of_isConst? h]
    rcases bool_cases v with rfl | rfl <;>
      rcases bool_cases (b.eval O leaves R env resets vals) with hb | hb <;> simp [hb]
  · rename_i w _ h
    rw [eq_of_isConst? h]
    rcases bool_cases w with rfl | rfl <;>
      rcases bool_cases (a.eval O leaves R env resets vals) with ha | ha <;> simp [ha]
  · split
    · rename_i h; rw [← h]; simp
    · rfl

theorem eval_impliesS (a b : Circuit S I .bool) :
    (impliesS a b).eval O leaves R env resets vals =
      (implies a b).eval O leaves R env resets vals := by
  simp [impliesS, implies, eval_orS, eval_notS]

theorem eval_allS {α : Type} (xs : List α) (f : α → Circuit S I .bool) :
    (allS xs f).eval O leaves R env resets vals =
      xs.foldr (fun x acc => (f x).eval O leaves R env resets vals &&& acc) 1#1 := by
  induction xs with
  | nil => rfl
  | cons x xs ih => simp only [allS, List.foldr] at ih ⊢; rw [eval_andS, eval_and, ih]

theorem eval_muxThenStep {τ : Ty} {c c' : Circuit S I .bool} {x₁ x₂ e r : Circuit S I τ}
    (h : muxThenStep c c' x₁ x₂ e = some r) :
    r.eval O leaves R env resets vals =
      (mux c (mux c' x₁ x₂) e).eval O leaves R env resets vals := by
  unfold muxThenStep at h
  split at h
  · rename_i hc
    cases h; rw [hc]; simp only [eval_mux]; split <;> simp_all
  · split at h
    · rename_i hx
      cases h; rw [← hx]
      simp only [eval_mux, eval_andS, eval_and]
      rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
        rcases bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;> simp [hc, hc']
    · split at h
      · rename_i hx
        cases h; rw [← hx]
        simp only [eval_mux, eval_andS, eval_and, eval_notS, eval_not]
        rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
          rcases bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;> simp [hc, hc']
      · cases h

theorem eval_muxElseStep {τ : Ty} {c c' : Circuit S I .bool} {t y₁ y₂ r : Circuit S I τ}
    (h : muxElseStep c c' t y₁ y₂ = some r) :
    r.eval O leaves R env resets vals =
      (mux c t (mux c' y₁ y₂)).eval O leaves R env resets vals := by
  unfold muxElseStep at h
  split at h
  · rename_i hc
    cases h; rw [hc]; simp only [eval_mux]; split <;> simp_all
  · split at h
    · rename_i hy
      cases h; rw [← hy]
      simp only [eval_mux, eval_orS, eval_or]
      rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
        rcases bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;> simp [hc, hc']
    · split at h
      · rename_i hy
        cases h; rw [← hy]
        simp only [eval_mux, eval_orS, eval_or, eval_notS, eval_not]
        rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
          rcases bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;> simp [hc, hc']
      · cases h

theorem eval_muxStep {τ : Ty} {c : Circuit S I .bool} {t e r : Circuit S I τ}
    (h : muxStep c t e = some r) :
    r.eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxStep at h
  split at h
  · rename_i v hc
    rw [eq_of_isConst? hc]
    cases h
    rcases bool_cases v with rfl | rfl <;> simp
  · split at h
    · rename_i hte
      cases h; rw [hte]; simp
    · split at h
      · rename_i c' x₁ x₂ _ ht
        rw [eq_of_asMux? ht]
        exact eval_muxThenStep h
      · rename_i c' y₁ y₂ _ he
        rw [eq_of_asMux? he]
        exact eval_muxElseStep h
      · cases h

theorem eval_muxS {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (muxS c t e).eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxS
  cases h : muxStep c t e with
  | none => rfl
  | some r => exact eval_muxStep h

theorem eval_muxBoolStep {c t e r : Circuit S I .bool} (h : muxBoolStep c t e = some r) :
    r.eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxBoolStep at h
  split at h
  · rename_i v ht
    rw [eq_of_isConst? ht]
    cases h
    rcases bool_cases v with rfl | rfl <;>
      rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases bool_cases (e.eval O leaves R env resets vals) with he | he <;>
      simp [hc, he, eval_andS, eval_orS, eval_notS]
  · rename_i w _ he
    rw [eq_of_isConst? he]
    cases h
    rcases bool_cases w with rfl | rfl <;>
      rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases bool_cases (t.eval O leaves R env resets vals) with ht | ht <;>
      simp [hc, ht, eval_andS, eval_orS, eval_notS]
  · split at h
    · rename_i a b ho
      split at h
      · rename_i hae
        cases h
        rw [eq_of_asOr? ho, ← hae]
        rcases bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
          rcases bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
          rcases bool_cases (b.eval O leaves R env resets vals) with hb | hb <;>
          simp [hc, ha, hb, eval_andS, eval_orS, eval, Binop.eval]
      · cases h
    · cases h

theorem eval_muxB (c t e : Circuit S I .bool) :
    (muxB c t e).eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxB
  split
  · exact eval_muxS c t e
  · split
    · rename_i hte; rw [hte]; simp
    · cases hb : muxBoolStep c t e with
      | some r => exact eval_muxBoolStep hb
      | none =>
        cases hs : muxStep c t e with
        | some r => simpa [Option.orElse, hs] using eval_muxStep hs
        | none => simp [Option.orElse]

end Lemmas

end Circuit

end Tuna
