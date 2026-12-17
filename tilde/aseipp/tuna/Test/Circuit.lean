-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit
-- Lets `#guard` evaluate circuits while this module elaborates.
meta import Tuna.Circuit

/-!
# Circuits

The denotation of circuits on a small scope, a register and a memory, and
the inputs of a small interface; and the smart constructors: what they
simplify, and that they evaluate as the gates they replace.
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
def I : Interface := ⟨[⟨"get", .bits 8, .bits 8, "clk"⟩], [⟨"put", .bits 8, "clk"⟩]⟩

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

/-- The value of a circuit on `R` and `env`, with the reset `rst`
asserted. -/
def ev {τ : Ty} (c : Circuit S I τ) : τ.denote :=
  c.eval .empty leaves R env (· == "rst")

/-- `r.rd0`. -/
def rd0 : Circuit S I (.bits 8) := .leafValue ⟨0, by decide⟩ ⟨0, by decide⟩ (.const 0)

/-- `m.rd1(a)`. -/
def mrd (a : Circuit S I (.bits 2)) : Circuit S I (.bits 8) :=
  .leafValue ⟨1, by decide⟩ ⟨1, by decide⟩ a

/-- The argument of `get`. -/
def getArg : Circuit S I (.bits 8) := .inputArg ⟨0, by decide⟩

/-- Whether `put` is called. -/
def putEn : Circuit S I .bool := .inputEn ⟨0, by decide⟩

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

/-! ## Smart constructors

`andS`, `orS`, `notS` fold constants and repeated operands; `muxS` takes a constant condition's
branch, folds equal branches, and flattens nested multiplexers; `muxB`
also turns Boolean multiplexers with a constant branch into gates. -/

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
-- The scheduler's `Mux(fire, L ∨ ℓ, L) → L ∨ (fire ∧ ℓ)`.
#guard (muxB putEn (orS (.inputReset "a") (.inputReset "b")) (.inputReset "a")).beq
  (or (.inputReset "a") (and putEn (.inputReset "b")))
-- Structural equality tells types and leaves apart.
#guard !(rd0.beq getArg) && !(mrd (.const 0)).beq (mrd (.const 1)) && rd0.beq rd0
#guard !((.const 0#8 : Circuit S I (.bits 8)).beq (.const 0#4 : Circuit S I (.bits 4)))

-- Each smart constructor evaluates as its gate, whatever the circuits and
-- the state.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (a b : Circuit S I .bool) :
    (andS a b).eval O lv st e rs = a.eval O lv st e rs &&& b.eval O lv st e rs := by
  rw [eval_andS, eval_and]

example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (c : Circuit S I .bool) (t u : Circuit S I (.bits 8)) :
    (muxS c t u).eval O lv st e rs =
      if c.eval O lv st e rs = 1#1 then t.eval O lv st e rs else u.eval O lv st e rs := by
  rw [eval_muxS, eval_mux]

example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (c t u : Circuit S I .bool) :
    (muxB c t u).eval O lv st e rs = (mux c t u).eval O lv st e rs :=
  eval_muxB c t u

-- `c ∧ 0 → 0` for every `c`, by cases on what `c` is.
example (a : Circuit S I .bool) : andS a zero = zero := by
  unfold andS
  cases a.isConst? <;> simp [isConst?]

-- `¬¬c → c` holds of the gate's value for every `c`.
example (O : Oracle) (lv : (j : Fin S.length) → Leaf S[j].2)
    (st : (j : Fin S.length) → (lv j).State O)
    (e : TickEnv I) (rs : String → Bool) (a : Circuit S I .bool) :
    (notS (notS a)).eval O lv st e rs = a.eval O lv st e rs := by
  simp [eval_notS]

-- `beq` is equality.
example (a b : Circuit S I (.bits 8)) (h : a.beq b = true) : a = b := eq_of_beq' h

end
