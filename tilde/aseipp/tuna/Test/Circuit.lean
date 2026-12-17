-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Basic
public import Tuna.Proofs.Circuit
-- Lets `#guard` evaluate circuits while this module elaborates.
meta import Tuna.Circuit.Basic

/-!
# Circuits

The denotation of circuits on a small scope, a register and a memory, the
inputs of a small interface, and the log of a previous item of a schedule;
and the smart constructors: what they simplify, and that they evaluate as
the gates they replace.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Circuit

/-! ## A scope and its state -/

/-- A byte register holding 5 at first. -/
def r : Reg := .mk' (.bits 8) 5

/-- Four bytes, the entry at `a` holding `0x10 + a`. -/
def m : Mem := { addr := 2, data := 8, clock := "clk", init := fun a => 0x10 + a.setWidth 8 }

/-- `r`, `m`. -/
def S : Scope := [("r", r.iface), ("m", m.iface)]

/-- One output, `get`, taking a byte; one input, `put`. -/
def I : Interface := ⟨["clk"], [], [⟨"get", .bits 8, .bits 8, "clk"⟩], [⟨"put", .bits 8, "clk"⟩]⟩

/-- The leaves of `S`. -/
def leaves : (j : Fin S.length) → Leaf S[j].2
  | ⟨0, _⟩ => .reg r
  | ⟨1, _⟩ => .mem m

/-- `r` holding 9 and `m` its initial contents. -/
def R : (j : Fin S.length) → (leaves j).State .empty
  | ⟨0, _⟩ => (9#8 : BitVec 8)
  | ⟨1, _⟩ => m.init

/-- `get` read with 3, `put` called with 0x42. -/
def env : TickEnv I where
  values
    | ⟨0, _⟩ => 3#8
    | ⟨_ + 1, h⟩ => absurd h (by simp [I])
  actions
    | ⟨0, _⟩ => some 0x42#8
    | ⟨_ + 1, h⟩ => absurd h (by simp [I])

/-- The log a previous item left: `r` read through port 0 and written
through port 1 with `0x21`, `m` written through port 0 with `0x37` at
address 2. -/
def vals : LogVals S :=
  .cons ⟨.cons true (.cons false .nil), .cons false (.cons true .nil),
      .cons (0#8 : BitVec 8) (.cons (0x21#8 : BitVec 8) .nil)⟩
    (.cons ⟨.cons false (.cons false .nil), .cons true (.cons false .nil),
      .cons (2#2 ++ 0x37#8 : BitVec 10) (.cons (0#10 : BitVec 10) .nil)⟩ .nil)

/-- The value of a circuit on `R` and `env`, with the reset `rst`
asserted, after an item that left the empty log. -/
def ev {τ : Ty} (c : Circuit S I τ) : τ.denote :=
  c.eval .empty leaves R env (· == "rst") .empty

/-- The value of a circuit as `ev` gives it, but after an item that left
`vals`. -/
def evv {τ : Ty} (c : Circuit S I τ) : τ.denote :=
  c.eval .empty leaves R env (· == "rst") vals

/-- `r.rd0`. -/
def rd0 : Circuit S I (.bits 8) := .leafValue ⟨0, by decide⟩ ⟨0, by decide⟩ (.const 0)

/-- `m.rd1(a)`. -/
def mrd (a : Circuit S I (.bits 2)) : Circuit S I (.bits 8) :=
  .leafValue ⟨1, by decide⟩ ⟨1, by decide⟩ a

/-- The argument of `get`. -/
def getArg : Circuit S I (.bits 8) := .inputArg ⟨0, by decide⟩

/-- Whether `put` is called. -/
def putEn : Circuit S I .bool := .inputEn ⟨0, by decide⟩

/-- Whether the previous item read `r` through port `p`. -/
def prd (p : Nat) (h : p < 2 := by decide) : Circuit S I .bool := .prevRd ⟨0, by decide⟩ ⟨p, h⟩

/-- Whether the previous item wrote `r` through port `p`. -/
def pwr (p : Nat) (h : p < 2 := by decide) : Circuit S I .bool := .prevWr ⟨0, by decide⟩ ⟨p, h⟩

/-- What the previous item wrote to `r` through port 1. -/
def pdata : Circuit S I (.bits 8) := .prevData ⟨0, by decide⟩ ⟨1, by decide⟩

/-- What the previous item wrote to `m` through port 0, address above
data. -/
def pmem : Circuit S I (.bits 10) := .prevData ⟨1, by decide⟩ ⟨0, by decide⟩

/-! ## Denotation -/

#guard ev rd0 == 9#8
#guard ev (.binop .add rd0 (.const 1)) == 10#8
#guard ev (mrd (.const 2)) == 0x12#8
#guard ev (mrd (.unop (.slice 0 2) getArg)) == 0x13#8
#guard ev getArg == 3#8
#guard ev putEn == 1#1
#guard ev (.inputActArg (S := S) (I := I) ⟨0, by decide⟩) == 0x42#8
#guard ev (.inputReset (S := S) (I := I) "rst") == 1#1
#guard ev (.inputReset (S := S) (I := I) "other") == 0#1
-- A register or a memory accepts every action call.
#guard ev (.leafReady (S := S) (I := I) ⟨0, by decide⟩ ⟨1, by decide⟩ (.const 7)) == 1#1
#guard ev (.mux (.binop .ult getArg rd0) (.const 0xaa#8) rd0) == 0xaa#8
#guard ev (.mux (.binop .ult rd0 getArg) (.const 0xaa#8) rd0) == 9#8
-- Every operator is the IR's own.
#guard ev (.binop .concat (.unop (.slice 4 4) rd0) (.unop (.slice 0 4) rd0)) == 9#8
#guard ev (.binop .ashr (.unop .not rd0) (.const 1#3)) == 0xfb#8
-- The log of the previous item: its flags and data, `0` in the empty log.
#guard evv (prd 0) == 1#1 && evv (prd 1) == 0#1 && evv (pwr 0) == 0#1 && evv (pwr 1) == 1#1
#guard evv pdata == 0x21#8 && evv pmem == 2#2 ++ 0x37#8
#guard ev (prd 0) == 0#1 && ev (pwr 1) == 0#1 && ev pdata == 0#8 && ev pmem == 0#10
#guard evv (.prevWr (S := S) (I := I) ⟨1, by decide⟩ ⟨0, by decide⟩) == 1#1
-- A port-1 read forwarding the previous item's port-1 write, and the
-- entry of `m` it wrote, read back through its address.
#guard evv (.mux (pwr 1) pdata rd0) == 0x21#8 && ev (.mux (pwr 1) pdata rd0) == 9#8
#guard evv (.unop (.slice 8 2) pmem) == 2#2 && evv (.unop (.zext 8) pmem) == 0x37#8
#guard evv (.binop .add pdata rd0) == 0x2a#8

/-! ## Smart constructors

`andS`, `orS`, `notS` fold constants and repeated operands, and
`andFoldS`, the compiler's optional fold, also an operand and an
implication from it; `muxS` takes a constant
condition's branch, folds equal branches, and flattens nested
multiplexers; `muxB` also turns Boolean multiplexers with a constant
branch into gates; `gateS` and `orBits`, the scheduler's one-hot merge
of data, fold what `muxS` does and `0 ∨ x`. -/

#guard (andS one putEn).beq putEn
#guard (andS putEn zero).beq (zero : Circuit S I .bool)
#guard (orS zero putEn).beq putEn
#guard (orS putEn one).beq (one : Circuit S I .bool)
#guard (notS (notS putEn)).beq putEn
#guard (notS (one : Circuit S I .bool)).beq (zero : Circuit S I .bool)
#guard (impliesS (zero : Circuit S I .bool) putEn).beq (one : Circuit S I .bool)
#guard (andS putEn putEn).beq putEn && (orS putEn putEn).beq putEn
#guard (allS [putEn, one, .inputReset "rst"] id).beq (and putEn (.inputReset "rst"))
#guard (allS [putEn, one, putEn] id).beq putEn
#guard (muxS one rd0 getArg).beq rd0
#guard (muxS putEn rd0 rd0).beq rd0
-- `Mux(c, Mux(c, x₁, x₂), y) → Mux(c, x₁, y)`
#guard (muxS putEn (mux putEn rd0 getArg) (.const 0)).beq (mux putEn rd0 (.const 0))
-- `Mux(c, Mux(c', x, y), y) → Mux(c ∧ c', x, y)`, with `c'` the reset.
#guard (muxS putEn (mux (.inputReset "rst") rd0 getArg) getArg).beq
  (mux (and putEn (.inputReset "rst")) rd0 getArg)
-- `Mux(c, x, Mux(c', x, y)) → Mux(c ∨ c', x, y)`
#guard (muxS putEn rd0 (mux (.inputReset "rst") rd0 getArg)).beq
  (mux (or putEn (.inputReset "rst")) rd0 getArg)
#guard (muxB putEn one zero).beq putEn
#guard (muxB putEn zero one).beq (not putEn)
#guard (muxB putEn (.inputReset "rst") zero).beq (and putEn (.inputReset "rst"))
-- `Mux(c, L ∨ ℓ, L) → L ∨ (c ∧ ℓ)`.
#guard (muxB putEn (orS (.inputReset "a") (.inputReset "b")) (.inputReset "a")).beq
  (or (.inputReset "a") (and putEn (.inputReset "b")))
-- Structural equality tells types and leaves apart.
#guard !(rd0.beq getArg) && !(mrd (.const 0)).beq (mrd (.const 1)) && rd0.beq rd0
#guard !((.const 0#8 : Circuit S I (.bits 8)).beq (.const 0#4 : Circuit S I (.bits 4)))
-- And the wires of the previous log: by leaf, method and kind.
#guard (prd 0).beq (prd 0) && !(prd 0).beq (prd 1) && !(prd 0).beq (pwr 0) && pdata.beq pdata
#guard !pdata.beq pmem && !pdata.beq rd0 && !(pwr 1).beq (.prevRd ⟨0, by decide⟩ ⟨1, by decide⟩)
#guard decide (prd 1 = prd 1) && !decide (pwr 0 = pwr 1)
-- A wire of the previous log is no constant: the smart constructors keep
-- it, and fold it as any other circuit.
#guard (prd 0).isConst?.isNone && (pdata.isConst? == none)
#guard (andS (pwr 0) one).beq (pwr 0) && (andS (pwr 0) (pwr 0)).beq (pwr 0)
#guard (orS (pwr 0) (pwr 1)).beq (or (pwr 0) (pwr 1)) && (notS (notS (prd 1))).beq (prd 1)
#guard (muxB putEn (orS (pwr 0) (prd 0)) (pwr 0)).beq (or (pwr 0) (and putEn (prd 0)))
#guard (muxS (pwr 1) (mux (pwr 1) pdata rd0) (.const 0)).beq (mux (pwr 1) pdata (.const 0))
#guard (muxS putEn pdata pdata).beq pdata
-- `a ∧ (¬a ∨ b) → a ∧ b`, a guarded rule's `fire` and a check of a write
-- whose flag is the guard; not when the implication is from another wire.
#guard (andFoldS putEn (impliesS putEn (pwr 0))).beq (and putEn (pwr 0))
#guard (andFoldS (pwr 0) (impliesS putEn (pwr 1))).beq (and (pwr 0) (or (not putEn) (pwr 1)))
-- `andFoldS` folds what `andS` does, and `andS` alone, Kôika's, keeps the
-- implication; `andWith` is one or the other.
#guard (andFoldS one putEn).beq putEn && (andFoldS putEn putEn).beq putEn
#guard (andS putEn (impliesS putEn (pwr 0))).beq (and putEn (or (not putEn) (pwr 0)))
#guard (andWith false putEn (impliesS putEn (pwr 0))).beq (andS putEn (impliesS putEn (pwr 0))) &&
  (andWith true putEn (impliesS putEn (pwr 0))).beq (and putEn (pwr 0))
-- The one-hot merge of a data wire: a gate folds as a multiplexer with
-- `0` does, and `orBits` drops a `0`.
#guard (gateS (zero : Circuit S I .bool) pdata).beq (.const 0 : Circuit S I (.bits 8))
#guard (gateS one pdata).beq pdata
#guard (gateS putEn (.const 0 : Circuit S I (.bits 8))).beq (.const 0 : Circuit S I (.bits 8))
#guard (gateS putEn (gateS (pwr 1) pdata)).beq (mux (and putEn (pwr 1)) pdata (.const 0))
#guard (orBits (.const 0) pdata).beq pdata && (orBits pdata (.const 0)).beq pdata
#guard (orBits pdata (gateS putEn rd0)).beq (binop .or pdata (mux putEn rd0 (.const 0)))

-- Each smart constructor evaluates as its gate, whatever the circuits, the
-- state and the previous log.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (vs : LogVals S) (a b : Circuit S I .bool) :
    (andS a b).eval O lv st e rs vs = a.eval O lv st e rs vs &&& b.eval O lv st e rs vs := by
  rw [eval_andS, eval_and]

example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (vs : LogVals S) (c : Circuit S I .bool)
    (t u : Circuit S I (.bits 8)) :
    (muxS c t u).eval O lv st e rs vs =
      if c.eval O lv st e rs vs = 1#1 then t.eval O lv st e rs vs else u.eval O lv st e rs vs := by
  rw [eval_muxS, eval_mux]

example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (vs : LogVals S) (c t u : Circuit S I .bool) :
    (muxB c t u).eval O lv st e rs vs = (mux c t u).eval O lv st e rs vs :=
  eval_muxB c t u

-- A wire of the previous log reads its value there.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O) (e : TickEnv I) (rs : String → Bool) :
    (pdata.eval O lv st e rs vals, (pwr 1).eval O lv st e rs vals) = (0x21#8, 1#1) := rfl

-- `Mux(fire, L ∨ ℓ, L)` over a wire of the previous log evaluates as the
-- multiplexer, whatever that log.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O) (e : TickEnv I) (rs : String → Bool)
    (vs : LogVals S) (fire ℓ : Circuit S I .bool) :
    (muxB fire (orS (pwr 0) ℓ) (pwr 0)).eval O lv st e rs vs =
      (mux fire (or (pwr 0) ℓ) (pwr 0)).eval O lv st e rs vs := by
  rw [eval_muxB, eval_mux, eval_mux, eval_orS]

-- The one-hot merge of a data wire evaluates as an OR of a gated write.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O) (e : TickEnv I) (rs : String → Bool)
    (vs : LogVals S) (g : Circuit S I .bool) (d : Circuit S I (.bits 8)) :
    (orBits pdata (gateS g d)).eval O lv st e rs vs =
      pdata.eval O lv st e rs vs |||
        if g.eval O lv st e rs vs = 1#1 then d.eval O lv st e rs vs else 0 := by
  rw [eval_orBits, eval_gateS]

-- `c ∧ 0 → 0` for every `c`, by cases on what `c` is.
example (a : Circuit S I .bool) : andS a zero = zero := by
  unfold andS
  cases a.isConst? <;> simp [isConst?]

-- `¬¬c → c` holds of the gate's value for every `c`.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (vs : LogVals S) (a : Circuit S I .bool) :
    (notS (notS a)).eval O lv st e rs vs = a.eval O lv st e rs vs := by
  simp [eval_notS]

-- `beq` is equality.
example (a b : Circuit S I (.bits 8)) (h : a.beq b = true) : a = b := eq_of_beq' h

end
