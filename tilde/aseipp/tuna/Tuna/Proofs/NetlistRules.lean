-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Netlist

/-!
# The peephole rules of the netlist are sound

`simplify`, and so `mkNode`, the emitter's way of adding a node to its
netlist (`Tuna.Backend.Netlist`), is sound (`simplify_sound`,
`mkNode_sound`, `MkSound` of `Tuna.Proofs.Netlist`): each rule gives the
position of a node of the node's width whose value, on every state,
environment and resets, is the node's, in a well-formed netlist that
extends the one it was given (`Builder.Adds`).

A set of rules is a function of the netlist as the node found it, of the
way to add the nodes a rule builds, and of what to do when no rule of the
set applies (`Tuna.Backend.Netlist`); what it gives is stated as `Holds`
of its computation, one lemma per set (`andRules_holds`,
`muxRules_holds`, …), by cases on its tests, and each rule is a lemma of
its own (`and_absorb_adds`, `then_and_adds`, `ashr_out_adds`, …) that
reads the operands as `BitVec`s of their widths (`prior_bv`) and computes
both values. The widths are those the rule checks: a node made from a
typed circuit always has them, and a gate of other widths is `0`, which
no rule assumes. The nodes a rule builds are added by `simplify` with
less fuel, sound and of the width asked by induction (`Adder`,
`simplify_adder`), each read in the netlist it extends
(`Builder.Adds.prior`, `Builder.Adds.prior_old`). Also `fold` as the IR's
operators at a typed circuit's widths (`fold_unop`, `fold_binop`), on
operands modulo their widths (`fold_mod`).
-/

@[expose] public section

namespace Tuna.Verilog

/-! ## `fold` -/

theorem ofNat_mod_pow (n a : Nat) : BitVec.ofNat n (a % 2 ^ n) = BitVec.ofNat n a :=
  BitVec.eq_of_toNat_eq (by simp)

/-- `fold` reads its operands as `BitVec`s of their widths: their values
modulo `2 ^ width`. -/
theorem fold_mod (op : Op) (w : Nat) (args : List (Nat × Nat)) :
    fold op w (args.map fun p => (p.1, p.2 % 2 ^ p.1)) = fold op w args := by
  rcases args with _ | ⟨⟨n, a⟩, _ | ⟨⟨m, c⟩, _ | ⟨q, l⟩⟩⟩ <;> cases op <;>
    simp [fold, ofNat_mod_pow] <;> by_cases h : m = n <;> simp [h, ofNat_mod_pow]

/-- A multiplexer is not folded. -/
theorem fold_mux (w : Nat) (args : List (Nat × Nat)) : fold .mux w args = none := by
  simp [fold]

/-- A unary gate of a typed circuit's widths folds as its operator. -/
theorem fold_unop {σ τ : Ty} (op : Unop σ τ) (a : Nat) :
    fold (Op.ofUnop op) τ.width [(σ.width, a)] = some (op.eval (BitVec.ofNat σ.width a)).toNat := by
  cases op <;> simp [fold, Op.ofUnop]

/-- A binary gate of a typed circuit's widths folds as its operator. -/
theorem fold_binop {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a c : Nat) :
    fold (Op.ofBinop op) τ.width [(σ₁.width, a), (σ₂.width, c)] =
      some (op.eval (BitVec.ofNat σ₁.width a) (BitVec.ofNat σ₂.width c)).toNat := by
  cases op <;> simp [fold, Op.ofBinop]

/-! ## Running the rules -/

/-- `Q` holds of the result and the final state of `m` run from `b`. -/
def Holds {α : Type} (m : StateM Builder α) (b : Builder) (Q : α → Builder → Prop) : Prop :=
  ∀ a b', m.run b = (a, b') → Q a b'

namespace Holds

variable {α β : Type} {b : Builder}

theorem pure {a : α} {Q : α → Builder → Prop} :
    Holds (Pure.pure a : StateM Builder α) b Q ↔ Q a b :=
  ⟨fun h => h _ _ rfl, fun h _ _ e => by cases e; exact h⟩

theorem bind {m : StateM Builder α} {f : α → StateM Builder β} {Q : β → Builder → Prop} :
    Holds (m >>= f) b Q ↔ Holds m b (fun a b₁ => Holds (f a) b₁ Q) := by
  constructor
  · intro h a b₁ hm a' b' hf
    apply h
    show (match m.run b with | (a, s) => f a s) = _
    rw [hm]
    exact hf
  · intro h a' b' e
    change (match m.run b with | (a, s) => f a s) = _ at e
    revert e
    cases hm : m.run b with
    | mk a b₁ => exact h a b₁ hm a' b'

theorem get {Q : Builder → Builder → Prop} :
    Holds (MonadState.get : StateM Builder Builder) b Q ↔ Q b b :=
  ⟨fun h => h _ _ rfl, fun h _ _ e => by cases e; exact h⟩

end Holds

/-- A way of adding a node that gives what `Builder.Adds` says: sound,
and the position of a node of the node's width. -/
def Adder (mk : Node → StateM Builder Nat) : Prop :=
  ∀ (b : Builder) (n : Node) (i : Nat) (b' : Builder), b.Wf → (∀ a ∈ n.args, a < b.nodes.size) →
    (mk n).run b = (i, b') → b.Adds n i b'

/-- `insert` is an `Adder`. -/
theorem insert_adder : Adder insert := fun _ _ _ _ hwf hn h => insert_adds hwf hn h

/-- An `Adder` is sound. -/
theorem Adder.sound {mk : Node → StateM Builder Nat} (h : Adder mk) : MkSound mk :=
  fun _ _ _ _ hwf hn e => (h _ _ _ _ hwf hn e).sound

/-- A node added by an `Adder`. -/
theorem Holds.add {mk : Node → StateM Builder Nat} (hmk : Adder mk) {b : Builder} {X : Node}
    {Q : Nat → Builder → Prop} (hwf : b.Wf) (hX : ∀ a ∈ X.args, a < b.nodes.size)
    (hQ : ∀ j b₁, b.Adds X j b₁ → Q j b₁) : Holds (mk X) b Q :=
  fun _ _ h => hQ _ _ (hmk b X _ _ hwf hX h)

/-- A node added after another, as a rule adds them. -/
theorem Holds.add_then {mk : Node → StateM Builder Nat} (hmk : Adder mk) {b : Builder} {X : Node}
    {f : Nat → StateM Builder Nat} {Q : Nat → Builder → Prop} (hwf : b.Wf)
    (hX : ∀ a ∈ X.args, a < b.nodes.size) (hQ : ∀ j b₁, b.Adds X j b₁ → Holds (f j) b₁ Q) :
    Holds (mk X >>= f) b Q :=
  Holds.bind.mpr (Holds.add hmk hwf hX hQ)

/-! ## What a rule must show -/

section Adds

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

namespace Builder.Adds

variable {b b₁ b' : Builder} {n X Y : Node} {i j : Nat}

/-- A rule that finds a node of the node's width and value. -/
theorem self (hwf : b.Wf) (hi : i < b.nodes.size) (hw : b.width i = n.width)
    (hv : ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      (Netlist.prior O leaves R env resets b.nodes i).2 = n.valueIn O leaves R env resets b.nodes) :
    b.Adds n i b :=
  ⟨hwf, Builder.Extends.refl _, hi, hw, fun O leaves R env resets => hv O leaves R env resets⟩

/-- A rule that adds a node of the node's width and value. -/
theorem of_eq (h : b.Adds X i b') (hw : X.width = n.width)
    (hv : ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      X.valueIn O leaves R env resets b.nodes = n.valueIn O leaves R env resets b.nodes) :
    b.Adds n i b' :=
  ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.1.trans hw, fun O leaves R env resets =>
    (h.2.2.2.2 O leaves R env resets).trans (hv O leaves R env resets)⟩

/-- A rule that adds a node `Y` after another: `Y`'s value there is the
node's. -/
theorem trans (h₁ : b.Adds X j b₁) (h₂ : b₁.Adds Y i b') (hw : Y.width = n.width)
    (hv : ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      Y.valueIn O leaves R env resets b₁.nodes = n.valueIn O leaves R env resets b.nodes) :
    b.Adds n i b' :=
  ⟨h₂.1, h₁.2.1.trans h₂.2.1, h₂.2.2.1, h₂.2.2.2.1.trans hw, fun O leaves R env resets =>
    (h₂.2.2.2.2 O leaves R env resets).trans (hv O leaves R env resets)⟩

/-- A rule that adds a node `Y` after others: `Y`'s value there is the
node's. -/
theorem of_ext (hext : b.Extends b₁) (h₂ : b₁.Adds Y i b') (hw : Y.width = n.width)
    (hv : ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      Y.valueIn O leaves R env resets b₁.nodes = n.valueIn O leaves R env resets b.nodes) :
    b.Adds n i b' :=
  ⟨h₂.1, hext.trans h₂.2.1, h₂.2.2.1, h₂.2.2.2.1.trans hw, fun O leaves R env resets =>
    (h₂.2.2.2.2 O leaves R env resets).trans (hv O leaves R env resets)⟩

theorem lt (h : b.Adds X j b₁) {a : Nat} (ha : a < b.nodes.size) : a < b₁.nodes.size :=
  Nat.lt_of_lt_of_le ha h.2.1.1

/-- What a node after the one added reads of it. -/
theorem prior (h : b.Adds X j b₁) :
    Netlist.prior O leaves R env resets b₁.nodes j = (X.width, X.valueIn O leaves R env resets b.nodes) := by
  unfold Netlist.prior
  rw [Netlist.width_eq, h.2.2.2.1, h.2.2.2.2]

/-- What a node after the one added reads of the nodes before. -/
theorem prior_old (hwf : b.Wf) (h : b.Adds X j b₁) {a : Nat} (ha : a < b.nodes.size) :
    Netlist.prior O leaves R env resets b₁.nodes a = Netlist.prior O leaves R env resets b.nodes a :=
  Netlist.prior_extends hwf h.2.1 ha

end Builder.Adds

/-! ## Values -/

theorem prior_fst (b : Builder) (a : Nat) :
    (Netlist.prior O leaves R env resets b.nodes a).1 = b.width a :=
  Netlist.width_eq b a

variable (O leaves R env resets) in
/-- An operand of width `w`: its value is a `BitVec w`'s. -/
theorem prior_bv (b : Builder) {a w : Nat} (hw : b.width a = w) :
    ∃ X : BitVec w, Netlist.prior O leaves R env resets b.nodes a = (w, X.toNat) := by
  have := Netlist.prior_lt (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) b.nodes a
  rw [prior_fst, hw] at this
  exact ⟨BitVec.ofNat w _, Prod.ext (by rw [prior_fst, hw]) (toNat_ofNat_lt' this).symm⟩
where
  toNat_ofNat_lt' {w a : Nat} (h : a < 2 ^ w) : (BitVec.ofNat w a).toNat = a := by
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt h]

variable (O leaves R env resets) in
/-- The value of a constant. -/
theorem prior_const {b : Builder} (hwf : b.Wf) {a v : Nat} (h : b.const? a = some v) :
    (Netlist.prior O leaves R env resets b.nodes a).2 = v % 2 ^ b.width a := by
  unfold Builder.const? at h
  split at h
  · rename_i w v' hg
    obtain rfl := Option.some.inj h
    unfold Builder.width
    rw [hg]
    unfold Builder.get at hg
    cases hn : b.nodes[a]? with
    | none =>
      rw [hn] at hg
      simp only [Option.getD_none, Node.const.injEq] at hg
      obtain ⟨rfl, rfl⟩ := hg
      have := Netlist.prior_lt (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
        b.nodes a
      rw [prior_fst] at this
      unfold Builder.width Builder.get at this
      rw [hn] at this
      simp only [Option.getD_none, Node.width, Nat.pow_zero, Nat.lt_one_iff] at this
      rw [this]
      rfl
    | some m =>
      rw [hn] at hg
      simp only [Option.getD_some] at hg
      subst hg
      unfold Netlist.prior
      rw [Netlist.values_getElem? hn (fun k _ m hm => hwf.2 k m hm)]
      rfl
  · cases h

variable (O leaves R env resets) in
/-- The value of a node, from the nodes before it. -/
theorem prior_get {b : Builder} (hwf : b.Wf) (a : Nat) :
    (Netlist.prior O leaves R env resets b.nodes a).2 = (b.get a).valueIn O leaves R env resets b.nodes := by
  unfold Builder.get
  cases hn : b.nodes[a]? with
  | none =>
    have ha : b.nodes.size ≤ a := Nat.le_of_not_lt fun h => by simp [h] at hn
    have : (Netlist.values O leaves R env resets b.nodes)[a]? = none :=
      Array.getElem?_eq_none (by rw [Netlist.values_size]; exact ha)
    simp [Netlist.prior, this, Node.valueIn, Node.value]
  | some m =>
    unfold Netlist.prior
    rw [Netlist.values_getElem? hn (fun k _ m hm => hwf.2 k m hm)]
    rfl

/-- A constant operand of width `w` is the constant at that width. -/
theorem bv_of_const {b : Builder} (hwf : b.Wf) {a w v : Nat} {X : BitVec w}
    (hp : Netlist.prior O leaves R env resets b.nodes a = (w, X.toNat)) (hw : b.width a = w)
    (h : b.const? a = some v) : X = BitVec.ofNat w v := by
  have := prior_const O leaves R env resets hwf h
  rw [hp, hw] at this
  exact BitVec.eq_of_toNat_eq (by simpa using this)

/-- An operand is the value of its node. -/
theorem bv_of_get {b : Builder} (hwf : b.Wf) {a w : Nat} {X : BitVec w} {m : Node}
    (hp : Netlist.prior O leaves R env resets b.nodes a = (w, X.toNat)) (h : b.get a = m) :
    X.toNat = m.valueIn O leaves R env resets b.nodes := by
  have := prior_get O leaves R env resets hwf a
  rw [hp, h] at this
  exact this

/-- The operands of a node are before it. -/
theorem get_args {b : Builder} (hwf : b.Wf) {z : Nat} {m : Node} (h : b.get z = m) :
    ∀ a ∈ m.args, a < b.nodes.size := by
  intro a ha
  unfold Builder.get at h
  cases hn : b.nodes[z]? with
  | none => rw [hn] at h; subst h; simp [Node.args] at ha
  | some m' =>
    rw [hn] at h
    simp only [Option.getD_some] at h
    subst h
    have := hwf.2 z _ hn a ha
    have := (Array.getElem?_eq_some_iff.mp hn).1
    omega

/-- The width of a node is that of the builder's. -/
theorem width_get {b : Builder} {z : Nat} {m : Node} (h : b.get z = m) : b.width z = m.width := by
  unfold Builder.width
  rw [h]

/-- The value of a gate but a choice is `fold`'s. -/
theorem valueIn_gate {op : Op} (hop : op ≠ .mux) (w : Nat) (args : List Nat) (nodes : Array Node) :
    (Node.gate op w args).valueIn O leaves R env resets nodes =
      (fold op w (args.map (Netlist.prior O leaves R env resets nodes))).getD 0 := by
  simp only [Node.valueIn, Node.value]
  split
  · exact absurd rfl hop
  · rfl

/-- The value of a choice. -/
theorem valueIn_mux (w c t e : Nat) (nodes : Array Node) :
    (Node.gate .mux w [c, t, e]).valueIn O leaves R env resets nodes =
      (if (Netlist.prior O leaves R env resets nodes c).2 % 2 = 1 then
        (Netlist.prior O leaves R env resets nodes t).2
      else (Netlist.prior O leaves R env resets nodes e).2) % 2 ^ w := rfl

end Adds

section Gates

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {nodes : Array Node} {w x y : Nat} {X Y : BitVec w}

/-- The values of the bitwise gates on operands of the gate's width. -/
theorem valueIn_and (hx : Netlist.prior O leaves R env resets nodes x = (w, X.toNat))
    (hy : Netlist.prior O leaves R env resets nodes y = (w, Y.toNat)) :
    (Node.gate .and w [x, y]).valueIn O leaves R env resets nodes = (X &&& Y).toNat := by
  rw [valueIn_gate (op := .and) nofun]
  simp [hx, hy, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_or (hx : Netlist.prior O leaves R env resets nodes x = (w, X.toNat))
    (hy : Netlist.prior O leaves R env resets nodes y = (w, Y.toNat)) :
    (Node.gate .or w [x, y]).valueIn O leaves R env resets nodes = (X ||| Y).toNat := by
  rw [valueIn_gate (op := .or) nofun]
  simp [hx, hy, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_xor (hx : Netlist.prior O leaves R env resets nodes x = (w, X.toNat))
    (hy : Netlist.prior O leaves R env resets nodes y = (w, Y.toNat)) :
    (Node.gate .xor w [x, y]).valueIn O leaves R env resets nodes = (X ^^^ Y).toNat := by
  rw [valueIn_gate (op := .xor) nofun]
  simp [hx, hy, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_not (hx : Netlist.prior O leaves R env resets nodes x = (w, X.toNat)) :
    (Node.gate .not w [x]).valueIn O leaves R env resets nodes = (~~~X).toNat := by
  rw [valueIn_gate (op := .not) nofun]
  simp [hx, fold, Unop.eval, BitVec.setWidth_eq]

theorem valueIn_const (w v : Nat) :
    (Node.const w v).valueIn O leaves R env resets nodes = (BitVec.ofNat w v).toNat := by
  simp [Node.valueIn, Node.value]

end Gates

/-- The operands of a gate, in the netlist. -/
theorem args1 {op : Op} {w a n : Nat} (ha : a < n) : ∀ x ∈ (Node.gate op w [a]).args, x < n := by
  intro x hx
  simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false] at hx
  subst hx; exact ha

theorem args2 {op : Op} {w a c n : Nat} (ha : a < n) (hc : c < n) :
    ∀ x ∈ (Node.gate op w [a, c]).args, x < n := by
  intro x hx
  simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with rfl | rfl <;> assumption

theorem args3 {op : Op} {w a c d n : Nat} (ha : a < n) (hc : c < n) (hd : d < n) :
    ∀ x ∈ (Node.gate op w [a, c, d]).args, x < n := by
  intro x hx
  simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with rfl | rfl | rfl <;> assumption

theorem args_const {w v n : Nat} : ∀ x ∈ (Node.const w v).args, x < n := by
  simp [Node.args]

/-- A bit is `0` or `1`. -/
theorem bv1_cases (C : BitVec 1) : C = 0#1 ∨ C = 1#1 := by grind

/-! ## Bitwise identities -/

section Bits

variable {w : Nat} (x y : BitVec w)

theorem bv_and_and_left : (x &&& y) &&& x = x &&& y := by grind
theorem bv_and_and_right : (x &&& y) &&& y = x &&& y := by grind
theorem bv_or_and_left : (x ||| y) &&& x = x := by grind
theorem bv_or_and_right : (x ||| y) &&& y = y := by grind
theorem bv_or_or_left : (x ||| y) ||| x = x ||| y := by grind
theorem bv_or_or_right : (x ||| y) ||| y = x ||| y := by grind
theorem bv_and_or_left : (x &&& y) ||| x = x := by grind
theorem bv_and_or_right : (x &&& y) ||| y = y := by grind
theorem bv_not_and : ~~~x &&& x = 0#w := by grind
theorem bv_not_or : ~~~x ||| x = BitVec.allOnes w := by grind

/-- `ones w` is all ones. -/
theorem bv_ones : BitVec.ofNat w (ones w) = BitVec.allOnes w := by
  apply BitVec.eq_of_toNat_eq
  rw [BitVec.toNat_ofNat, BitVec.toNat_allOnes, ones]
  exact Nat.mod_eq_of_lt (Nat.sub_lt (Nat.two_pow_pos _) Nat.one_pos)

end Bits

/-! ## `and`, `or`, `xor` -/

section Bitwise

variable {b b₁ : Builder} {w z o j : Nat}

theorem and_self_adds (hwf : b.Wf) (hz : z < b.nodes.size) (hwz : b.width z = w) :
    b.Adds (.gate .and w [z, z]) z b := by
  refine Builder.Adds.self hwf hz (by simp [Node.width, hwz]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  rw [valueIn_and hpz hpz, hpz, BitVec.and_self]

theorem and_zero_adds (hwf : b.Wf) (hwz : b.width z = w) (hwo : b.width o = w)
    (hc : b.const? z = some 0) (h : b.Adds (.const w 0) j b₁) : b.Adds (.gate .and w [z, o]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain rfl := bv_of_const hwf hpz hwz hc
  rw [valueIn_and hpz hpo, valueIn_const]
  simp

theorem and_ones_adds (hwf : b.Wf) (ho : o < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) (hc : b.const? z = some (ones w)) : b.Adds (.gate .and w [z, o]) o b := by
  refine Builder.Adds.self hwf ho (by simp [Node.width, hwo]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain rfl := bv_of_const hwf hpz hwz hc
  rw [valueIn_and hpz hpo, hpo, bv_ones, BitVec.allOnes_and]

theorem and_not_adds (hwf : b.Wf) (hwz : b.width z = w) (hwo : b.width o = w)
    (hg : b.get z = .gate .not w [o]) (h : b.Adds (.const w 0) j b₁) :
    b.Adds (.gate .and w [z, o]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  have hz := bv_of_get hwf hpz hg
  rw [valueIn_not hpo] at hz
  obtain rfl := BitVec.eq_of_toNat_eq hz
  rw [valueIn_and hpz hpo, valueIn_const, bv_not_and]

theorem and_and_adds (hwf : b.Wf) (hz : z < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) {wz p q : Nat} (hg : b.get z = .gate .and wz [p, q]) (hpq : p = o ∨ q = o)
    (hwp : b.width p = w) (hwq : b.width q = w) : b.Adds (.gate .and w [z, o]) z b := by
  refine Builder.Adds.self hwf hz (by simp [Node.width, hwz]) fun O leaves R env resets => ?_
  have hwz' := width_get hg
  simp only [Node.width] at hwz'
  rw [hwz] at hwz'
  subst hwz'
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain ⟨P, hpp⟩ := prior_bv O leaves R env resets b hwp
  obtain ⟨Q, hpq'⟩ := prior_bv O leaves R env resets b hwq
  have hzv := bv_of_get hwf hpz hg
  rw [valueIn_and hpp hpq'] at hzv
  obtain rfl := BitVec.eq_of_toNat_eq hzv
  rw [valueIn_and hpz hpo, hpz]
  rcases hpq with rfl | rfl
  · rw [hpp] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_and_and_left]
  · rw [hpq'] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_and_and_right]

theorem and_absorb_adds (hwf : b.Wf) (ho : o < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) {wz p q : Nat} (hg : b.get z = .gate .or wz [p, q]) (hpq : p = o ∨ q = o)
    (hwp : b.width p = w) (hwq : b.width q = w) : b.Adds (.gate .and w [z, o]) o b := by
  refine Builder.Adds.self hwf ho (by simp [Node.width, hwo]) fun O leaves R env resets => ?_
  have hwz' := width_get hg
  simp only [Node.width] at hwz'
  rw [hwz] at hwz'
  subst hwz'
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain ⟨P, hpp⟩ := prior_bv O leaves R env resets b hwp
  obtain ⟨Q, hpq'⟩ := prior_bv O leaves R env resets b hwq
  have hzv := bv_of_get hwf hpz hg
  rw [valueIn_or hpp hpq'] at hzv
  obtain rfl := BitVec.eq_of_toNat_eq hzv
  rw [valueIn_and hpz hpo, hpo]
  rcases hpq with rfl | rfl
  · rw [hpp] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_or_and_left]
  · rw [hpq'] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_or_and_right]

theorem and_comm_adds {x y i : Nat} {b' : Builder} (hwx : b.width x = w) (hwy : b.width y = w)
    (h : b.Adds (.gate .and w [y, x]) i b') : b.Adds (.gate .and w [x, y]) i b' := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
  rw [valueIn_and hpy hpx, valueIn_and hpx hpy, BitVec.and_comm]

end Bitwise

/-- The rules of `z & o` (`andWith`), for a node `n` that `z & o` stands for. -/
theorem andWith_holds {b : Builder} (hwf : b.Wf) {w z o : Nat} (hz : z < b.nodes.size)
    (ho : o < b.nodes.size) (hwz : b.width z = w) (hwo : b.width o = w) {n : Node}
    (hn : ∀ i b', b.Adds (.gate .and w [z, o]) i b' → b.Adds n i b')
    {k : StateM Builder Nat} (hk : Holds k b (b.Adds n)) :
    Holds (andWith b w z o k) b (b.Adds n) := by
  unfold andWith
  split
  · rename_i hc
    simp only [beq_iff_eq] at hc
    exact Holds.add insert_adder hwf (by simp [Node.args]) fun j b₁ h =>
      hn _ _ (and_zero_adds hwf hwz hwo hc h)
  split
  · rename_i hc
    simp only [beq_iff_eq] at hc
    exact Holds.pure.mpr (hn _ _ (and_ones_adds hwf ho hwz hwo hc))
  split
  · rename_i hg
    simp only [beq_iff_eq] at hg
    exact Holds.add insert_adder hwf (by simp [Node.args]) fun j b₁ h =>
      hn _ _ (and_not_adds hwf hwz hwo hg h)
  simp only []
  split
  · rename_i wz p q hg
    split
    · rename_i hc
      simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at hc
      obtain ⟨⟨hpq, hwp⟩, hwq⟩ := hc
      exact Holds.pure.mpr (hn _ _ (and_and_adds hwf hz hwz hwo hg hpq hwp hwq))
    · split
      · rename_i hg'
        rw [hg] at hg'
        cases hg'
      · exact hk
  · split
    · rename_i wz p q hg
      split
      · rename_i hc
        simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at hc
        obtain ⟨⟨hpq, hwp⟩, hwq⟩ := hc
        exact Holds.pure.mpr (hn _ _ (and_absorb_adds hwf ho hwz hwo hg hpq hwp hwq))
      · exact hk
    · exact hk

/-- The rules of `x & y`. -/
theorem andRules_holds {b : Builder} (hwf : b.Wf) {w x y : Nat} (hx : x < b.nodes.size)
    (hy : y < b.nodes.size) {k : StateM Builder Nat} (hk : Holds k b (b.Adds (.gate .and w [x, y]))) :
    Holds (andRules b w x y k) b (b.Adds (.gate .and w [x, y])) := by
  unfold andRules
  split
  · rename_i hw
    obtain ⟨hwx, hwy⟩ := hw
    split
    · rename_i he
      simp only [beq_iff_eq] at he
      subst he
      exact Holds.pure.mpr (and_self_adds hwf hx hwx)
    · exact andWith_holds hwf hx hy hwx hwy (fun _ _ h => h)
        (andWith_holds hwf hy hx hwy hwx (fun _ _ h => and_comm_adds hwx hwy h) hk)
  · exact hk

section Or

variable {b b₁ : Builder} {w z o j : Nat}

theorem or_self_adds (hwf : b.Wf) (hz : z < b.nodes.size) (hwz : b.width z = w) :
    b.Adds (.gate .or w [z, z]) z b := by
  refine Builder.Adds.self hwf hz (by simp [Node.width, hwz]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  rw [valueIn_or hpz hpz, hpz, BitVec.or_self]

theorem or_zero_adds (hwf : b.Wf) (ho : o < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) (hc : b.const? z = some 0) : b.Adds (.gate .or w [z, o]) o b := by
  refine Builder.Adds.self hwf ho (by simp [Node.width, hwo]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain rfl := bv_of_const hwf hpz hwz hc
  rw [valueIn_or hpz hpo, hpo]
  simp

theorem or_ones_adds (hwf : b.Wf) (hwz : b.width z = w) (hwo : b.width o = w)
    (hc : b.const? z = some (ones w)) (h : b.Adds (.const w (ones w)) j b₁) :
    b.Adds (.gate .or w [z, o]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain rfl := bv_of_const hwf hpz hwz hc
  rw [valueIn_or hpz hpo, valueIn_const, bv_ones, BitVec.allOnes_or]

theorem or_not_adds (hwf : b.Wf) (hwz : b.width z = w) (hwo : b.width o = w)
    (hg : b.get z = .gate .not w [o]) (h : b.Adds (.const w (ones w)) j b₁) :
    b.Adds (.gate .or w [z, o]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  have hz := bv_of_get hwf hpz hg
  rw [valueIn_not hpo] at hz
  obtain rfl := BitVec.eq_of_toNat_eq hz
  rw [valueIn_or hpz hpo, valueIn_const, bv_not_or, bv_ones]

theorem or_or_adds (hwf : b.Wf) (hz : z < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) {wz p q : Nat} (hg : b.get z = .gate .or wz [p, q]) (hpq : p = o ∨ q = o)
    (hwp : b.width p = w) (hwq : b.width q = w) : b.Adds (.gate .or w [z, o]) z b := by
  refine Builder.Adds.self hwf hz (by simp [Node.width, hwz]) fun O leaves R env resets => ?_
  have hwz' := width_get hg
  simp only [Node.width] at hwz'
  rw [hwz] at hwz'
  subst hwz'
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain ⟨P, hpp⟩ := prior_bv O leaves R env resets b hwp
  obtain ⟨Q, hpq'⟩ := prior_bv O leaves R env resets b hwq
  have hzv := bv_of_get hwf hpz hg
  rw [valueIn_or hpp hpq'] at hzv
  obtain rfl := BitVec.eq_of_toNat_eq hzv
  rw [valueIn_or hpz hpo, hpz]
  rcases hpq with rfl | rfl
  · rw [hpp] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_or_or_left]
  · rw [hpq'] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_or_or_right]

theorem or_absorb_adds (hwf : b.Wf) (ho : o < b.nodes.size) (hwz : b.width z = w)
    (hwo : b.width o = w) {wz p q : Nat} (hg : b.get z = .gate .and wz [p, q]) (hpq : p = o ∨ q = o)
    (hwp : b.width p = w) (hwq : b.width q = w) : b.Adds (.gate .or w [z, o]) o b := by
  refine Builder.Adds.self hwf ho (by simp [Node.width, hwo]) fun O leaves R env resets => ?_
  have hwz' := width_get hg
  simp only [Node.width] at hwz'
  rw [hwz] at hwz'
  subst hwz'
  obtain ⟨Z, hpz⟩ := prior_bv O leaves R env resets b hwz
  obtain ⟨X, hpo⟩ := prior_bv O leaves R env resets b hwo
  obtain ⟨P, hpp⟩ := prior_bv O leaves R env resets b hwp
  obtain ⟨Q, hpq'⟩ := prior_bv O leaves R env resets b hwq
  have hzv := bv_of_get hwf hpz hg
  rw [valueIn_and hpp hpq'] at hzv
  obtain rfl := BitVec.eq_of_toNat_eq hzv
  rw [valueIn_or hpz hpo, hpo]
  rcases hpq with rfl | rfl
  · rw [hpp] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_and_or_left]
  · rw [hpq'] at hpo; obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpo).2
    rw [bv_and_or_right]

theorem or_comm_adds {x y i : Nat} {b' : Builder} (hwx : b.width x = w) (hwy : b.width y = w)
    (h : b.Adds (.gate .or w [y, x]) i b') : b.Adds (.gate .or w [x, y]) i b' := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
  rw [valueIn_or hpy hpx, valueIn_or hpx hpy, BitVec.or_comm]

end Or

/-- The rules of `z | o` (`orWith`), for a node `n` that `z | o` stands for. -/
theorem orWith_holds {b : Builder} (hwf : b.Wf) {w z o : Nat} (hz : z < b.nodes.size)
    (ho : o < b.nodes.size) (hwz : b.width z = w) (hwo : b.width o = w) {n : Node}
    (hn : ∀ i b', b.Adds (.gate .or w [z, o]) i b' → b.Adds n i b')
    {k : StateM Builder Nat} (hk : Holds k b (b.Adds n)) :
    Holds (orWith b w z o k) b (b.Adds n) := by
  unfold orWith
  split
  · rename_i hc
    simp only [beq_iff_eq] at hc
    exact Holds.pure.mpr (hn _ _ (or_zero_adds hwf ho hwz hwo hc))
  split
  · rename_i hc
    simp only [beq_iff_eq] at hc
    exact Holds.add insert_adder hwf args_const fun j b₁ h =>
      hn _ _ (or_ones_adds hwf hwz hwo hc h)
  split
  · rename_i hg
    simp only [beq_iff_eq] at hg
    exact Holds.add insert_adder hwf args_const fun j b₁ h =>
      hn _ _ (or_not_adds hwf hwz hwo hg h)
  simp only []
  split
  · rename_i wz p q hg
    split
    · rename_i hc
      simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at hc
      obtain ⟨⟨hpq, hwp⟩, hwq⟩ := hc
      exact Holds.pure.mpr (hn _ _ (or_or_adds hwf hz hwz hwo hg hpq hwp hwq))
    · split
      · rename_i hg'
        rw [hg] at hg'
        cases hg'
      · exact hk
  · split
    · rename_i wz p q hg
      split
      · rename_i hc
        simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at hc
        obtain ⟨⟨hpq, hwp⟩, hwq⟩ := hc
        exact Holds.pure.mpr (hn _ _ (or_absorb_adds hwf ho hwz hwo hg hpq hwp hwq))
      · exact hk
    · exact hk

/-- The one-hot merge: `Mux(c, d, 0) | Mux(c', d, 0)` is `Mux(c ∨ c', d, 0)`. -/
theorem or_onehot_adds {b b₁ b' : Builder} (hwf : b.Wf) {w x y c c' t e e' wx wy j i : Nat}
    (hwx : b.width x = w) (hwy : b.width y = w)
    (hgx : b.get x = .gate .mux wx [c, t, e]) (hgy : b.get y = .gate .mux wy [c', t, e'])
    (he : b.const? e = some 0) (he' : b.const? e' = some 0) (hwc : b.width c = 1)
    (hwc' : b.width c' = 1) (ht : t < b.nodes.size) (hel : e < b.nodes.size)
    (h₁ : b.Adds (.gate .or 1 [c, c']) j b₁) (h₂ : b₁.Adds (.gate .mux w [j, t, e]) i b') :
    b.Adds (.gate .or w [x, y]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  have hwx' := width_get hgx
  have hwy' := width_get hgy
  simp only [Node.width] at hwx' hwy'
  rw [hwx] at hwx'
  rw [hwy] at hwy'
  subst hwx' hwy'
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨C', hpc'⟩ := prior_bv O leaves R env resets b hwc'
  have hX := bv_of_get hwf hpx hgx
  have hY := bv_of_get hwf hpy hgy
  have hE := prior_const O leaves R env resets hwf he
  have hE' := prior_const O leaves R env resets hwf he'
  rw [valueIn_mux, hpc, hE] at hX
  rw [valueIn_mux, hpc', hE'] at hY
  rw [valueIn_mux, h₁.prior, h₁.prior_old hwf ht, h₁.prior_old hwf hel, hE, valueIn_or hpc hpc',
    valueIn_or hpx hpy, BitVec.toNat_or X Y, hX, hY]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases C' with rfl | rfl <;> simp

/-- The rules of `x | y`, the one-hot merge last. -/
theorem orRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {w x y : Nat} (hx : x < b.nodes.size) (hy : y < b.nodes.size) {k : StateM Builder Nat}
    (hk : Holds k b (b.Adds (.gate .or w [x, y]))) :
    Holds (orRules s b w x y k) b (b.Adds (.gate .or w [x, y])) := by
  unfold orRules
  split
  · rename_i hw
    obtain ⟨hwx, hwy⟩ := hw
    split
    · rename_i he
      simp only [beq_iff_eq] at he
      subst he
      exact Holds.pure.mpr (or_self_adds hwf hx hwx)
    · refine orWith_holds hwf hx hy hwx hwy (fun _ _ h => h)
        (orWith_holds hwf hy hx hwy hwx (fun _ _ h => or_comm_adds hwx hwy h) ?_)
      simp only []
      split
      · rename_i wx c t e hgx
        split
        · rename_i wy c' t' e' hgy
          split
          · rename_i hc
            simp only [Bool.and_eq_true, beq_iff_eq] at hc
            obtain ⟨⟨⟨⟨rfl, he⟩, he'⟩, hwc⟩, hwc'⟩ := hc
            have hax := get_args hwf hgx
            have hay := get_args hwf hgy
            simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
              forall_eq] at hax hay
            refine Holds.add_then hs hwf (args2 hax.1 hay.1) fun j b₁ h₁ => ?_
            refine Holds.add hs h₁.1 (args3 h₁.2.2.1 (h₁.lt hax.2.1) (h₁.lt hax.2.2)) fun i b' h₂ => ?_
            exact or_onehot_adds hwf hwx hwy hgx hgy he he' hwc hwc' hax.2.1 hax.2.2 h₁ h₂
          · exact hk
        · exact hk
      · exact hk
  · exact hk

/-- The rules of `x ^ y`. -/
theorem xorRules_holds {b : Builder} (hwf : b.Wf) {w x y : Nat} (hx : x < b.nodes.size)
    (hy : y < b.nodes.size) {k : StateM Builder Nat} (hk : Holds k b (b.Adds (.gate .xor w [x, y]))) :
    Holds (xorRules b w x y k) b (b.Adds (.gate .xor w [x, y])) := by
  unfold xorRules
  split
  · rename_i hw
    obtain ⟨hwx, hwy⟩ := hw
    split
    · -- `0 ^ y` is `y`
      rename_i hc
      simp only [beq_iff_eq] at hc
      refine Holds.pure.mpr (Builder.Adds.self hwf hy (by simp [Node.width, hwy]) fun O leaves R env resets => ?_)
      obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
      obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
      obtain rfl := bv_of_const hwf hpx hwx hc
      rw [valueIn_xor hpx hpy, hpy]
      simp
    split
    · -- `x ^ 0` is `x`
      rename_i hc
      simp only [beq_iff_eq] at hc
      refine Holds.pure.mpr (Builder.Adds.self hwf hx (by simp [Node.width, hwx]) fun O leaves R env resets => ?_)
      obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
      obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
      obtain rfl := bv_of_const hwf hpy hwy hc
      rw [valueIn_xor hpx hpy, hpx]
      simp
    exact hk
  · exact hk

/-! ## Unary gates, shifts and concatenations -/

section Ops

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {nodes : Array Node} {w n m a s x y : Nat}

/-- The values of the unary gates, shifts and concatenations, from their
operands as `BitVec`s. -/
theorem valueIn_zext {A : BitVec n} (ha : Netlist.prior O leaves R env resets nodes a = (n, A.toNat)) :
    (Node.gate .zext w [a]).valueIn O leaves R env resets nodes = (A.setWidth w).toNat := by
  rw [valueIn_gate (op := .zext) nofun]
  simp [ha, fold, Unop.eval, BitVec.setWidth_eq]

theorem valueIn_sext {A : BitVec n} (ha : Netlist.prior O leaves R env resets nodes a = (n, A.toNat)) :
    (Node.gate .sext w [a]).valueIn O leaves R env resets nodes = (A.signExtend w).toNat := by
  rw [valueIn_gate (op := .sext) nofun]
  simp [ha, fold, Unop.eval, BitVec.setWidth_eq]

theorem valueIn_slice {lo : Nat} {A : BitVec n}
    (ha : Netlist.prior O leaves R env resets nodes a = (n, A.toNat)) :
    (Node.gate (.slice lo) w [a]).valueIn O leaves R env resets nodes = (A.extractLsb' lo w).toNat := by
  rw [valueIn_gate (op := .slice lo) nofun]
  simp [ha, fold, Unop.eval, BitVec.setWidth_eq]

theorem valueIn_shl {A : BitVec w} {Sv : BitVec m}
    (ha : Netlist.prior O leaves R env resets nodes a = (w, A.toNat))
    (hs : Netlist.prior O leaves R env resets nodes s = (m, Sv.toNat)) :
    (Node.gate .shl w [a, s]).valueIn O leaves R env resets nodes =
      (if Sv.toNat < w then A <<< Sv.toNat else 0).toNat := by
  rw [valueIn_gate (op := .shl) nofun]
  simp [ha, hs, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_lshr {A : BitVec w} {Sv : BitVec m}
    (ha : Netlist.prior O leaves R env resets nodes a = (w, A.toNat))
    (hs : Netlist.prior O leaves R env resets nodes s = (m, Sv.toNat)) :
    (Node.gate .lshr w [a, s]).valueIn O leaves R env resets nodes = (A >>> Sv.toNat).toNat := by
  rw [valueIn_gate (op := .lshr) nofun]
  simp [ha, hs, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_ashr {A : BitVec w} {Sv : BitVec m}
    (ha : Netlist.prior O leaves R env resets nodes a = (w, A.toNat))
    (hs : Netlist.prior O leaves R env resets nodes s = (m, Sv.toNat)) :
    (Node.gate .ashr w [a, s]).valueIn O leaves R env resets nodes = (A.sshiftRight Sv.toNat).toNat := by
  rw [valueIn_gate (op := .ashr) nofun]
  simp [ha, hs, fold, Binop.eval, BitVec.setWidth_eq]

theorem valueIn_concat {X : BitVec n} {Y : BitVec m}
    (hx : Netlist.prior O leaves R env resets nodes x = (n, X.toNat))
    (hy : Netlist.prior O leaves R env resets nodes y = (m, Y.toNat)) (hw : n + m = w) :
    (Node.gate .concat w [x, y]).valueIn O leaves R env resets nodes = (X ++ Y).toNat := by
  subst hw
  rw [valueIn_gate (op := .concat) nofun]
  simp [hx, hy, fold, Binop.eval, BitVec.setWidth_eq]

end Ops

/-- A value of no bits is `0`. -/
theorem toNat_zero_width (X : BitVec 0) : X.toNat = 0 := by
  have := X.isLt
  simp only [Nat.pow_zero, Nat.lt_one_iff] at this
  exact this

/-- An arithmetic shift by the width or more is the sign bit repeated. -/
theorem bv_ashr_out {w : Nat} (A : BitVec w) (k : Nat) (hk : w ≤ k) :
    (A.extractLsb' (w - 1) 1).signExtend w = A.sshiftRight k := by grind

section OpRules

variable {b b₁ b' : Builder} {w a x y j i : Nat}

theorem not_not_adds (hwf : b.Wf) (hx : x < b.nodes.size) (hwa : b.width a = w)
    (hg : b.get a = .gate .not w [x]) (hwx : b.width x = w) : b.Adds (.gate .not w [a]) x b := by
  refine Builder.Adds.self hwf hx (by simp [Node.width, hwx]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  have hav := bv_of_get hwf hpa hg
  rw [valueIn_not hpx] at hav
  obtain rfl := BitVec.eq_of_toNat_eq hav
  rw [valueIn_not hpa, hpx, BitVec.not_not]

theorem zext_adds (hwf : b.Wf) (ha : a < b.nodes.size) (hwa : b.width a = w) :
    b.Adds (.gate .zext w [a]) a b := by
  refine Builder.Adds.self hwf ha (by simp [Node.width, hwa]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  rw [valueIn_zext hpa, hpa, BitVec.setWidth_eq]

theorem slice_zero_adds (hwf : b.Wf) (ha : a < b.nodes.size) (hwa : b.width a = w) :
    b.Adds (.gate (.slice 0) w [a]) a b := by
  refine Builder.Adds.self hwf ha (by simp [Node.width, hwa]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  rw [valueIn_slice hpa, hpa, BitVec.extractLsb'_toNat]
  simp [Nat.mod_eq_of_lt A.isLt]

theorem slice_past_adds {lo : Nat} (hlo : b.width a ≤ lo) (h : b.Adds (.const w 0) j b₁) :
    b.Adds (.gate (.slice lo) w [a]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b rfl
  rw [valueIn_slice hpa, valueIn_const, BitVec.extractLsb'_toNat, Nat.shiftRight_eq_div_pow,
    Nat.div_eq_of_lt (Nat.lt_of_lt_of_le A.isLt (Nat.pow_le_pow_right (by decide) hlo))]
  simp

theorem concat_left_adds (hwf : b.Wf) (hy : y < b.nodes.size) (hwx : b.width x = 0)
    (hwy : b.width y = w) : b.Adds (.gate .concat w [x, y]) y b := by
  refine Builder.Adds.self hwf hy (by simp [Node.width, hwy]) fun O leaves R env resets => ?_
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
  rw [valueIn_concat hpx hpy (Nat.zero_add w), hpy, BitVec.toNat_append, toNat_zero_width X]
  simp

theorem concat_right_adds (hwf : b.Wf) (hx : x < b.nodes.size) (hwy : b.width y = 0)
    (hwx : b.width x = w) : b.Adds (.gate .concat w [x, y]) x b := by
  refine Builder.Adds.self hwf hx (by simp [Node.width, hwx]) fun O leaves R env resets => ?_
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b hwx
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b hwy
  rw [valueIn_concat hpx hpy (Nat.add_zero w), hpx, BitVec.toNat_append, toNat_zero_width Y]
  simp

theorem shl_zero_adds (hwf : b.Wf) (ha : a < b.nodes.size) (hw0 : w ≠ 0) (hwa : b.width a = w)
    {s : Nat} (hc : b.const? s = some 0) : b.Adds (.gate .shl w [a, s]) a b := by
  refine Builder.Adds.self hwf ha (by simp [Node.width, hwa]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  rw [valueIn_shl hpa hps, hpa]
  simp [Nat.pos_of_ne_zero hw0]

theorem lshr_zero_adds (hwf : b.Wf) (ha : a < b.nodes.size) (hwa : b.width a = w)
    {s : Nat} (hc : b.const? s = some 0) : b.Adds (.gate .lshr w [a, s]) a b := by
  refine Builder.Adds.self hwf ha (by simp [Node.width, hwa]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  rw [valueIn_lshr hpa hps, hpa]
  simp

theorem ashr_zero_adds (hwf : b.Wf) (ha : a < b.nodes.size) (hwa : b.width a = w)
    {s : Nat} (hc : b.const? s = some 0) : b.Adds (.gate .ashr w [a, s]) a b := by
  refine Builder.Adds.self hwf ha (by simp [Node.width, hwa]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  rw [valueIn_ashr hpa hps, hpa]
  simp

theorem shl_out_adds (hwf : b.Wf) (hwa : b.width a = w) {s v : Nat} (hc : b.const? s = some v)
    (hv : w ≤ v % 2 ^ b.width s) (h : b.Adds (.const w 0) j b₁) :
    b.Adds (.gate .shl w [a, s]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  have hn : ¬ ((BitVec.ofNat (b.width s) v).toNat < w) := by rw [BitVec.toNat_ofNat]; omega
  rw [valueIn_shl hpa hps, valueIn_const]
  simp only [hn, ↓reduceIte]
  simp

theorem lshr_out_adds (hwf : b.Wf) (hwa : b.width a = w) {s v : Nat} (hc : b.const? s = some v)
    (hv : w ≤ v % 2 ^ b.width s) (h : b.Adds (.const w 0) j b₁) :
    b.Adds (.gate .lshr w [a, s]) j b₁ := by
  refine h.of_eq (by simp [Node.width]) fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  rw [valueIn_lshr hpa hps, valueIn_const, BitVec.toNat_ushiftRight, BitVec.toNat_ofNat v,
    Nat.shiftRight_eq_div_pow,
    Nat.div_eq_of_lt (Nat.lt_of_lt_of_le A.isLt (Nat.pow_le_pow_right (by decide) hv))]
  simp

theorem ashr_out_adds (hwf : b.Wf) (hwa : b.width a = w) {s v : Nat}
    (hc : b.const? s = some v) (hv : w ≤ v % 2 ^ b.width s)
    (h₁ : b.Adds (.gate (.slice (w - 1)) 1 [a]) j b₁) (h₂ : b₁.Adds (.gate .sext w [j]) i b') :
    b.Adds (.gate .ashr w [a, s]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hwa
  obtain ⟨Sv, hps⟩ := prior_bv O leaves R env resets b rfl
  obtain rfl := bv_of_const hwf hps rfl hc
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_slice hpa] at hj
  simp only [Node.width] at hj
  rw [valueIn_sext hj, valueIn_ashr hpa hps, BitVec.toNat_ofNat v, bv_ashr_out A _ hv]

end OpRules

/-- The rules of a shift. -/
theorem shiftRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {op : Op} (hop : op = .shl ∨ op = .lshr ∨ op = .ashr) {w a sh : Nat} (hw0 : w ≠ 0)
    (ha : a < b.nodes.size) {k : StateM Builder Nat} (hk : Holds k b (b.Adds (.gate op w [a, sh]))) :
    Holds (shiftRules s b op w a sh k) b (b.Adds (.gate op w [a, sh])) := by
  unfold shiftRules
  split
  · rename_i hwa
    split
    · rename_i hc
      refine Holds.pure.mpr ?_
      rcases hop with rfl | rfl | rfl
      · exact shl_zero_adds hwf ha hw0 hwa hc
      · exact lshr_zero_adds hwf ha hwa hc
      · exact ashr_zero_adds hwf ha hwa hc
    · simp only []
      split
      · rename_i v hc
        split
        · rename_i hv
          rcases hop with rfl | rfl | rfl
          · exact Holds.add insert_adder hwf args_const fun j b₁ h => shl_out_adds hwf hwa hc hv h
          · exact Holds.add insert_adder hwf args_const fun j b₁ h => lshr_out_adds hwf hwa hc hv h
          · refine Holds.add_then hs hwf (args1 ha) fun j b₁ h₁ => ?_
            exact Holds.add hs h₁.1 (args1 h₁.2.2.1) fun i b' h₂ =>
              ashr_out_adds hwf hwa hc hv h₁ h₂
        · exact hk
      · exact hk
  · exact hk

/-- The rules of a gate by its operator. -/
theorem opRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {op : Op} {w : Nat} {args : List Nat} (hw0 : w ≠ 0) (hargs : ∀ a ∈ args, a < b.nodes.size)
    {k : StateM Builder Nat} (hk : Holds k b (b.Adds (.gate op w args))) :
    Holds (opRules s b op w args k) b (b.Adds (.gate op w args)) := by
  unfold opRules
  simp only []
  split
  · -- `¬¬x` is `x`
    rename_i a
    have ha : a < b.nodes.size := hargs a (by simp)
    split
    · rename_i w' x hg
      split
      · rename_i hc
        obtain ⟨rfl, hwx⟩ := hc
        have hwa := width_get hg
        simp only [Node.width] at hwa
        exact Holds.pure.mpr (not_not_adds hwf (get_args hwf hg x (by simp [Node.args])) hwa hg hwx)
      · exact hk
    · exact hk
  · exact andRules_holds hwf (hargs _ (by simp)) (hargs _ (by simp)) hk
  · exact orRules_holds hs hwf (hargs _ (by simp)) (hargs _ (by simp)) hk
  · exact xorRules_holds hwf (hargs _ (by simp)) (hargs _ (by simp)) hk
  · -- `zext` to the same width
    rename_i a
    split
    · rename_i hwa
      exact Holds.pure.mpr (zext_adds hwf (hargs a (by simp)) hwa)
    · exact hk
  · -- `slice` of all the bits, or past them
    rename_i lo a
    split
    · rename_i hc
      obtain ⟨rfl, hwa⟩ := hc
      exact Holds.pure.mpr (slice_zero_adds hwf (hargs a (by simp)) hwa)
    · split
      · rename_i hlo
        exact Holds.add insert_adder hwf args_const fun j b₁ h => slice_past_adds hlo h
      · exact hk
  · exact shiftRules_holds hs hwf (Or.inl rfl) hw0 (hargs _ (by simp)) hk
  · exact shiftRules_holds hs hwf (Or.inr (Or.inl rfl)) hw0 (hargs _ (by simp)) hk
  · exact shiftRules_holds hs hwf (Or.inr (Or.inr rfl)) hw0 (hargs _ (by simp)) hk
  · -- a concatenation with an empty half
    rename_i x y
    split
    · rename_i hc
      exact Holds.pure.mpr (concat_left_adds hwf (hargs y (by simp)) hc.1 hc.2)
    · split
      · rename_i hc
        exact Holds.pure.mpr (concat_right_adds hwf (hargs x (by simp)) hc.1 hc.2)
      · exact hk
  · exact hk

/-! ## The halves of a concatenation -/

theorem concat_toNat {n m : Nat} (X : BitVec n) (Y : BitVec m) :
    (X ++ Y).toNat = Y.toNat + X.toNat * 2 ^ m := by
  rw [BitVec.toNat_append, ← Nat.shiftLeft_add_eq_or_of_lt Y.isLt, Nat.shiftLeft_eq, Nat.add_comm]

section Halves

variable {b : Builder} {w a x y : Nat}

/-- The value of a concatenation `a` of `x` above `y`. -/
theorem concat_value {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (hwf : b.Wf) {wa : Nat} (hg : b.get a = .gate .concat wa [x, y])
    (hw : b.width a = b.width x + b.width y) :
    ∃ (X : BitVec (b.width x)) (Y : BitVec (b.width y)),
      Netlist.prior O leaves R env resets b.nodes x = (b.width x, X.toNat) ∧
      Netlist.prior O leaves R env resets b.nodes y = (b.width y, Y.toNat) ∧
      (Netlist.prior O leaves R env resets b.nodes a).2 = Y.toNat + X.toNat * 2 ^ b.width y := by
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b hw
  obtain ⟨X, hpx⟩ := prior_bv O leaves R env resets b (rfl : b.width x = b.width x)
  obtain ⟨Y, hpy⟩ := prior_bv O leaves R env resets b (rfl : b.width y = b.width y)
  have hwa := width_get hg
  simp only [Node.width] at hwa
  have hv := bv_of_get hwf hpa hg
  rw [valueIn_concat hpx hpy (by rw [← hwa, hw]), concat_toNat] at hv
  exact ⟨X, Y, hpx, hpy, by rw [hpa, hv]⟩

/-- The value of the slice or truncation `n` of a concatenation `a`, from
the value of `a`. -/
theorem sliced_value {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
    {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
    {lo : Nat} {n : Node} (hn : n = .gate (.slice lo) w [a] ∨ (n = .gate .zext w [a] ∧ lo = 0)) :
    n.valueIn O leaves R env resets b.nodes =
      ((Netlist.prior O leaves R env resets b.nodes a).2 / 2 ^ lo) % 2 ^ w := by
  obtain ⟨A, hpa⟩ := prior_bv O leaves R env resets b (rfl : b.width a = b.width a)
  rcases hn with rfl | ⟨rfl, rfl⟩
  · rw [valueIn_slice hpa, BitVec.extractLsb'_toNat, Nat.shiftRight_eq_div_pow, hpa]
  · rw [valueIn_zext hpa, BitVec.toNat_setWidth, hpa]
    simp

theorem halves_hi_adds (hwf : b.Wf) (hx : x < b.nodes.size) {wa : Nat}
    (hg : b.get a = .gate .concat wa [x, y]) (hw : b.width a = b.width x + b.width y)
    {lo : Nat} {n : Node} (hn : n = .gate (.slice lo) w [a] ∨ (n = .gate .zext w [a] ∧ lo = 0))
    (hlo : lo = b.width y) (hwx : w = b.width x) : b.Adds n x b := by
  refine Builder.Adds.self hwf hx (by rcases hn with rfl | ⟨rfl, _⟩ <;> simp [Node.width, hwx])
    fun O leaves R env resets => ?_
  obtain ⟨X, Y, hpx, _, hpa⟩ := concat_value O leaves R env resets hwf hg hw
  rw [sliced_value hn, hpa, hpx, hlo, hwx, Nat.add_mul_div_right _ _ (Nat.two_pow_pos _),
    Nat.div_eq_of_lt Y.isLt, Nat.zero_add, Nat.mod_eq_of_lt X.isLt]

theorem halves_lo_adds (hwf : b.Wf) (hy : y < b.nodes.size) {wa : Nat}
    (hg : b.get a = .gate .concat wa [x, y]) (hw : b.width a = b.width x + b.width y)
    {lo : Nat} {n : Node} (hn : n = .gate (.slice lo) w [a] ∨ (n = .gate .zext w [a] ∧ lo = 0))
    (hlo : lo = 0) (hwy : w = b.width y) : b.Adds n y b := by
  refine Builder.Adds.self hwf hy (by rcases hn with rfl | ⟨rfl, _⟩ <;> simp [Node.width, hwy])
    fun O leaves R env resets => ?_
  obtain ⟨X, Y, _, hpy, hpa⟩ := concat_value O leaves R env resets hwf hg hw
  rw [sliced_value hn, hpa, hpy, hlo, hwy, Nat.pow_zero, Nat.div_one, Nat.add_mul_mod_self_right,
    Nat.mod_eq_of_lt Y.isLt]

end Halves

/-- The halves of a concatenation under a slice or a truncation. -/
theorem halvesRules_holds {b : Builder} (hwf : b.Wf) {op : Op} {w : Nat} {args : List Nat}
    {k : StateM Builder Nat} (hk : Holds k b (b.Adds (.gate op w args))) :
    Holds (halvesRules b op w args k) b (b.Adds (.gate op w args)) := by
  unfold halvesRules
  simp only []
  split
  · rename_i lo a
    split
    · rename_i wa x y hg
      have hxy := get_args hwf hg
      simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
        forall_eq] at hxy
      split
      · rename_i hw
        simp only []
        split
        · rename_i hc
          exact Holds.pure.mpr (halves_hi_adds hwf hxy.1 hg hw (Or.inl rfl) hc.1 hc.2)
        · split
          · rename_i hc
            exact Holds.pure.mpr (halves_lo_adds hwf hxy.2 hg hw (Or.inl rfl) hc.1 hc.2)
          · exact hk
      · exact hk
    · exact hk
  · rename_i a
    split
    · rename_i wa x y hg
      have hxy := get_args hwf hg
      simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
        forall_eq] at hxy
      split
      · rename_i hw
        simp only []
        split
        · rename_i hc
          exact Holds.pure.mpr (halves_hi_adds hwf hxy.1 hg hw (Or.inr ⟨rfl, rfl⟩) hc.1 hc.2)
        · split
          · rename_i hc
            exact Holds.pure.mpr (halves_lo_adds hwf hxy.2 hg hw (Or.inr ⟨rfl, rfl⟩) rfl hc.2)
          · exact hk
      · exact hk
    · exact hk
  · exact hk

/-! ## A unary gate on a choice of constants -/

/-- `op` of a choice of two constants is the choice of `op` of each. -/
theorem unary_mux_adds {b b₁ b₂ b' : Builder} (hwf : b.Wf) {op : Op} {w a wa c t e vt ve ft fe j₁ j₂ i : Nat}
    (hg : b.get a = .gate .mux wa [c, t, e]) (hc : c < b.nodes.size)
    (hvt : b.const? t = some vt) (hve : b.const? e = some ve)
    (hwt : b.width t = b.width a) (hwe : b.width e = b.width a)
    (hft : fold op w [(b.width t, vt)] = some ft) (hfe : fold op w [(b.width e, ve)] = some fe)
    (h₁ : b.Adds (.const w ft) j₁ b₁) (h₂ : b₁.Adds (.const w fe) j₂ b₂)
    (h₃ : b₂.Adds (.gate .mux w [c, j₁, j₂]) i b') : b.Adds (.gate op w [a]) i b' := by
  have hop : op ≠ .mux := by rintro rfl; rw [fold_mux] at hft; cases hft
  refine Builder.Adds.of_ext (h₁.2.1.trans h₂.2.1) h₃ rfl fun O leaves R env resets => ?_
  have hwa := width_get hg
  simp only [Node.width] at hwa
  have hpa := prior_get O leaves R env resets hwf a
  rw [hg, valueIn_mux, prior_const O leaves R env resets hwf hvt,
    prior_const O leaves R env resets hwf hve, hwt, hwe, ← hwa] at hpa
  rw [valueIn_mux, Netlist.prior_extends hwf (h₁.2.1.trans h₂.2.1) hc,
    Netlist.prior_extends h₁.1 h₂.2.1 h₁.2.2.1, h₁.prior, h₂.prior, valueIn_const, valueIn_const,
    valueIn_gate hop, List.map, List.map, BitVec.toNat_ofNat, BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (fold_lt hft), Nat.mod_eq_of_lt (fold_lt hfe)]
  have hpa' : Netlist.prior O leaves R env resets b.nodes a =
      (b.width a, (Netlist.prior O leaves R env resets b.nodes a).2) := Prod.ext (prior_fst b a) rfl
  have hmod : ∀ v, fold op w [(b.width a, v % 2 ^ b.width a)] = fold op w [(b.width a, v)] :=
    fun v => fold_mod op w [(b.width a, v)]
  rw [hpa', hpa]
  rw [hwt] at hft
  rw [hwe] at hfe
  by_cases hcnd : (Netlist.prior O leaves R env resets b.nodes c).2 % 2 = 1
  · simp only [hcnd, ↓reduceIte, Nat.mod_mod, hmod, hft, Option.getD_some,
      Nat.mod_eq_of_lt (fold_lt hft)]
  · simp only [hcnd, ↓reduceIte, Nat.mod_mod, hmod, hfe, Option.getD_some,
      Nat.mod_eq_of_lt (fold_lt hfe)]

/-- A unary gate on a choice of two constants. -/
theorem unaryMuxRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {op : Op} {w : Nat} {args : List Nat} {k : StateM Builder Nat}
    (hk : Holds k b (b.Adds (.gate op w args))) :
    Holds (unaryMuxRules s b op w args k) b (b.Adds (.gate op w args)) := by
  unfold unaryMuxRules
  simp only []
  split
  · rename_i a
    split
    · rename_i wa c t e hg
      have hcte := get_args hwf hg
      simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
        forall_eq] at hcte
      split
      · rename_i vt ve hvt hve
        split
        · rename_i hw
          split
          · rename_i ft fe hft hfe
            refine Holds.add_then insert_adder hwf args_const fun j₁ b₁ h₁ => ?_
            refine Holds.add_then insert_adder h₁.1 args_const fun j₂ b₂ h₂ => ?_
            refine Holds.add hs h₂.1 (args3 (h₂.lt (h₁.lt hcte.1)) (h₂.lt h₁.2.2.1) h₂.2.2.1)
              fun i b' h₃ => ?_
            exact unary_mux_adds hwf hg hcte.1 hvt hve hw.1 hw.2 hft hfe h₁ h₂ h₃
          · exact hk
        · exact hk
      · exact hk
    · exact hk
  · exact hk

/-! ## Constant folding -/

/-- The constants a gate's operands are, as `gateRules` collects them, are
the operands' widths and values modulo their widths. -/
theorem consts_map {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    {b : Builder} (hwf : b.Wf) : ∀ (args : List Nat),
    (args.filterMap fun a => Option.map (fun v => (b.width a, v)) (b.const? a)).length = args.length →
    (args.filterMap fun a => Option.map (fun v => (b.width a, v)) (b.const? a)).map
        (fun p => (p.1, p.2 % 2 ^ p.1)) =
      args.map (Netlist.prior O leaves R env resets b.nodes)
  | [], _ => rfl
  | a :: l, h => by
    cases hc : b.const? a with
    | none =>
      simp only [List.filterMap_cons, hc, Option.map_none, List.length_cons] at h
      have := List.length_filterMap_le (fun a => Option.map (fun v => (b.width a, v)) (b.const? a)) l
      omega
    | some v =>
      simp only [List.filterMap_cons, hc, Option.map_some, List.length_cons,
        Nat.add_right_cancel_iff] at h
      simp only [List.filterMap_cons, hc, Option.map_some, List.map_cons,
        consts_map O leaves R env resets hwf l h]
      congr 1
      exact Prod.ext (prior_fst b a).symm (prior_const O leaves R env resets hwf hc).symm

theorem const_fold_adds {b b₁ : Builder} (hwf : b.Wf) {op : Op} {w v j : Nat} {args : List Nat}
    (h : (args.filterMap fun a => Option.map (fun v => (b.width a, v)) (b.const? a)).length =
      args.length)
    (hf : fold op w (args.filterMap fun a => Option.map (fun v => (b.width a, v)) (b.const? a)) =
      some v)
    (h₁ : b.Adds (.const w v) j b₁) : b.Adds (.gate op w args) j b₁ := by
  have hop : op ≠ .mux := by rintro rfl; rw [fold_mux] at hf; cases hf
  refine h₁.of_eq rfl fun O leaves R env resets => ?_
  rw [valueIn_const, valueIn_gate hop, ← consts_map O leaves R env resets hwf args h, fold_mod, hf,
    BitVec.toNat_ofNat, Nat.mod_eq_of_lt (fold_lt hf)]
  rfl

/-- The rules of a gate but a choice: constant folding, then the others. -/
theorem gateRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {op : Op} {w : Nat} {args : List Nat} (hw0 : w ≠ 0) (hargs : ∀ a ∈ args, a < b.nodes.size) :
    Holds (gateRules s b (.gate op w args) op w args) b (b.Adds (.gate op w args)) := by
  unfold gateRules
  simp only []
  have hrest := opRules_holds hs hwf hw0 hargs (halvesRules_holds hwf
    (unaryMuxRules_holds hs hwf
      (Holds.add (X := .gate op w args) insert_adder hwf hargs fun _ _ h => h)))
  split
  · rename_i hlen
    split
    · rename_i v hf
      exact Holds.add insert_adder hwf args_const fun j b₁ h => const_fold_adds hwf hlen hf h
    · exact hrest
  · exact hrest

/-! ## Multiplexers -/

section Mux

variable {b b₁ b₂ b' : Builder} {w c t e j i : Nat}

/-- `Mux(c, t, t)` is `t`. -/
theorem mux_same_adds (hwf : b.Wf) (ht : t < b.nodes.size) (hwt : b.width t = w) :
    b.Adds (.gate .mux w [c, t, t]) t b := by
  refine Builder.Adds.self hwf ht (by simp [Node.width, hwt]) fun O leaves R env resets => ?_
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  rw [valueIn_mux, hpt, ite_self, Nat.mod_eq_of_lt T.isLt]

/-- A constant condition picks its branch. -/
theorem mux_const_adds (hwf : b.Wf) (ht : t < b.nodes.size) (he : e < b.nodes.size)
    (hwc : b.width c = 1) (hwt : b.width t = w) (hwe : b.width e = w) {v : Nat}
    (hv : b.const? c = some v) : b.Adds (.gate .mux w [c, t, e]) (if v % 2 = 1 then t else e) b := by
  refine Builder.Adds.self hwf (by split <;> assumption) (by split <;> simp [Node.width, *])
    fun O leaves R env resets => ?_
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  have hc := prior_const O leaves R env resets hwf hv
  rw [hwc, Nat.pow_one] at hc
  rw [valueIn_mux, hc, Nat.mod_mod]
  split <;> simp [hpt, hpe, Nat.mod_eq_of_lt T.isLt, Nat.mod_eq_of_lt E.isLt]

/-! ### Boolean multiplexers -/

theorem bool_10_adds (hwf : b.Wf) (hc : c < b.nodes.size) (hwc : b.width c = 1)
    (hwt : b.width t = 1) (hwe : b.width e = 1) (hvt : b.const? t = some 1) (hve : b.const? e = some 0) :
    b.Adds (.gate .mux 1 [c, t, e]) c b := by
  refine Builder.Adds.self hwf hc (by simp [Node.width, hwc]) fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpt hwt hvt
  obtain rfl := bv_of_const hwf hpe hwe hve
  rw [valueIn_mux, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> decide

theorem bool_01_adds (hwf : b.Wf) (hwc : b.width c = 1) (hwt : b.width t = 1) (hwe : b.width e = 1)
    (hvt : b.const? t = some 0) (hve : b.const? e = some 1) (h : b.Adds (.gate .not 1 [c]) j b₁) :
    b.Adds (.gate .mux 1 [c, t, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpt hwt hvt
  obtain rfl := bv_of_const hwf hpe hwe hve
  rw [valueIn_mux, valueIn_not hpc, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> decide

theorem bool_1x_adds (hwf : b.Wf) (hwc : b.width c = 1) (hwt : b.width t = 1) (hwe : b.width e = 1)
    (hvt : b.const? t = some 1) (h : b.Adds (.gate .or 1 [c, e]) j b₁) :
    b.Adds (.gate .mux 1 [c, t, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpt hwt hvt
  rw [valueIn_mux, valueIn_or hpc hpe, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases E with rfl | rfl <;> decide

theorem bool_x0_adds (hwf : b.Wf) (hwc : b.width c = 1) (hwt : b.width t = 1) (hwe : b.width e = 1)
    (hve : b.const? e = some 0) (h : b.Adds (.gate .and 1 [c, t]) j b₁) :
    b.Adds (.gate .mux 1 [c, t, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpe hwe hve
  rw [valueIn_mux, valueIn_and hpc hpt, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases T with rfl | rfl <;> decide

theorem bool_0x_adds (hwf : b.Wf) (he : e < b.nodes.size) (hwc : b.width c = 1)
    (hwt : b.width t = 1) (hwe : b.width e = 1) (hvt : b.const? t = some 0)
    (h₁ : b.Adds (.gate .not 1 [c]) j b₁) (h₂ : b₁.Adds (.gate .and 1 [j, e]) i b') :
    b.Adds (.gate .mux 1 [c, t, e]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpt hwt hvt
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_not hpc] at hj
  simp only [Node.width] at hj
  have he' := h₁.prior_old (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) hwf he
  rw [hpe] at he'
  rw [valueIn_and hj he', valueIn_mux, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases E with rfl | rfl <;> decide

theorem bool_x1_adds (hwf : b.Wf) (ht : t < b.nodes.size) (hwc : b.width c = 1)
    (hwt : b.width t = 1) (hwe : b.width e = 1) (hve : b.const? e = some 1)
    (h₁ : b.Adds (.gate .not 1 [c]) j b₁) (h₂ : b₁.Adds (.gate .or 1 [j, t]) i b') :
    b.Adds (.gate .mux 1 [c, t, e]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain rfl := bv_of_const hwf hpe hwe hve
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_not hpc] at hj
  simp only [Node.width] at hj
  have ht' := h₁.prior_old (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) hwf ht
  rw [hpt] at ht'
  rw [valueIn_or hj ht', valueIn_mux, hpc, hpt, hpe]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases T with rfl | rfl <;> decide

/-- `Mux(c, c, e)` is `c ∨ e`. -/
theorem bool_tc_adds (hwc : b.width c = 1) (hwe : b.width e = 1)
    (h : b.Adds (.gate .or 1 [c, e]) j b₁) : b.Adds (.gate .mux 1 [c, c, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  rw [valueIn_mux, valueIn_or hpc hpe, hpc, hpe]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases E with rfl | rfl <;> decide

/-- `Mux(c, t, c)` is `c ∧ t`. -/
theorem bool_ec_adds (hwc : b.width c = 1) (hwt : b.width t = 1)
    (h : b.Adds (.gate .and 1 [c, t]) j b₁) : b.Adds (.gate .mux 1 [c, t, c]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  rw [valueIn_mux, valueIn_and hpc hpt, hpc, hpt]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases T with rfl | rfl <;> decide

/-- `Mux(c, e ∨ x, e)` is `e ∨ (c ∧ x)`. -/
theorem bool_or_adds (hwf : b.Wf) (he : e < b.nodes.size) (hwc : b.width c = 1)
    (hwt : b.width t = 1) (hwe : b.width e = 1) {wt p q : Nat} (hg : b.get t = .gate .or wt [p, q])
    (hpq : p = e ∨ q = e) (hwp : b.width p = 1) (hwq : b.width q = 1)
    (h₁ : b.Adds (.gate .and 1 [c, if p = e then q else p]) j b₁)
    (h₂ : b₁.Adds (.gate .or 1 [e, j]) i b') : b.Adds (.gate .mux 1 [c, t, e]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  have hwt' := width_get hg
  simp only [Node.width] at hwt'
  rw [hwt] at hwt'
  subst hwt'
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨T, hpt⟩ := prior_bv O leaves R env resets b hwt
  obtain ⟨E, hpe⟩ := prior_bv O leaves R env resets b hwe
  obtain ⟨P, hpp⟩ := prior_bv O leaves R env resets b hwp
  obtain ⟨Q, hpq'⟩ := prior_bv O leaves R env resets b hwq
  have htv := bv_of_get hwf hpt hg
  rw [valueIn_or hpp hpq'] at htv
  obtain rfl := BitVec.eq_of_toNat_eq htv
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  simp only [Node.width] at hj
  have he' := h₁.prior_old (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) hwf he
  rw [hpe] at he'
  rcases hpq with rfl | rfl
  · simp only [↓reduceIte] at hj
    rw [valueIn_and hpc hpq'] at hj
    rw [valueIn_or he' hj, valueIn_mux, hpc, hpt, hpe]
    rw [hpp] at hpe
    obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpe).2
    rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases P with rfl | rfl <;>
      rcases bv1_cases Q with rfl | rfl <;> decide
  · by_cases hpe' : p = q
    · subst hpe'
      obtain rfl : P = Q := BitVec.eq_of_toNat_eq (Prod.mk.inj (hpp.symm.trans hpq')).2
      simp only [↓reduceIte] at hj
      rw [valueIn_and hpc hpq'] at hj
      rw [valueIn_or he' hj, valueIn_mux, hpc, hpt, hpe]
      rw [hpq'] at hpe
      obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpe).2
      rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases P with rfl | rfl <;> decide
    · simp only [hpe', ↓reduceIte] at hj
      rw [valueIn_and hpc hpp] at hj
      rw [valueIn_or he' hj, valueIn_mux, hpc, hpt, hpe]
      rw [hpq'] at hpe
      obtain rfl := BitVec.eq_of_toNat_eq (Prod.mk.inj hpe).2
      rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases P with rfl | rfl <;>
        rcases bv1_cases Q with rfl | rfl <;> decide

end Mux

/-! ### A choice in a branch of a choice (Kôika §6.4) -/

section Koika

variable {b b₁ b₂ b' : Builder} {w c t e c' j j₁ j₂ i : Nat}

/-- `Mux(c, Mux(c, x₁, x₂), e)` is `Mux(c, x₁, e)`. -/
theorem then_same_adds (hwf : b.Wf) (hwt : b.width t = w) {wt x₁ x₂ : Nat}
    (hg : b.get t = .gate .mux wt [c, x₁, x₂]) (h : b.Adds (.gate .mux w [c, x₁, e]) j b₁) :
    b.Adds (.gate .mux w [c, t, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  have hwt' := width_get hg
  simp only [Node.width] at hwt'
  rw [hwt] at hwt'
  subst hwt'
  have htv := prior_get O leaves R env resets hwf t
  rw [hg, valueIn_mux] at htv
  rw [valueIn_mux, valueIn_mux, htv]
  split <;> simp_all

/-- `Mux(c, Mux(c', x₁, e), e)` is `Mux(c ∧ c', x₁, e)`. -/
theorem then_and_adds (hwf : b.Wf) (he : e < b.nodes.size) (hwc : b.width c = 1)
    (hwt : b.width t = w) (hwc' : b.width c' = 1) {wt x₁ : Nat} (hx₁ : x₁ < b.nodes.size)
    (hg : b.get t = .gate .mux wt [c', x₁, e]) (h₁ : b.Adds (.gate .and 1 [c, c']) j b₁)
    (h₂ : b₁.Adds (.gate .mux w [j, x₁, e]) i b') : b.Adds (.gate .mux w [c, t, e]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  have hwt' := width_get hg
  simp only [Node.width] at hwt'
  rw [hwt] at hwt'
  subst hwt'
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨C', hpc'⟩ := prior_bv O leaves R env resets b hwc'
  have htv := prior_get O leaves R env resets hwf t
  rw [hg, valueIn_mux, hpc'] at htv
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_and hpc hpc'] at hj
  rw [valueIn_mux, valueIn_mux, hj, h₁.prior_old hwf hx₁, h₁.prior_old hwf he, hpc, htv]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases C' with rfl | rfl <;> simp

/-- `Mux(c, Mux(c', e, x₂), e)` is `Mux(c ∧ ¬c', x₂, e)`. -/
theorem then_andnot_adds (hwf : b.Wf) (hc : c < b.nodes.size) (he : e < b.nodes.size)
    (hwc : b.width c = 1) (hwt : b.width t = w) (hwc' : b.width c' = 1) {wt x₂ : Nat}
    (hx₂ : x₂ < b.nodes.size) (hg : b.get t = .gate .mux wt [c', e, x₂])
    (h₁ : b.Adds (.gate .not 1 [c']) j₁ b₁) (h₂ : b₁.Adds (.gate .and 1 [c, j₁]) j₂ b₂)
    (h₃ : b₂.Adds (.gate .mux w [j₂, x₂, e]) i b') : b.Adds (.gate .mux w [c, t, e]) i b' := by
  refine Builder.Adds.of_ext (h₁.2.1.trans h₂.2.1) h₃ rfl fun O leaves R env resets => ?_
  have hwt' := width_get hg
  simp only [Node.width] at hwt'
  rw [hwt] at hwt'
  subst hwt'
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨C', hpc'⟩ := prior_bv O leaves R env resets b hwc'
  have htv := prior_get O leaves R env resets hwf t
  rw [hg, valueIn_mux, hpc'] at htv
  have hj₁ := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_not hpc'] at hj₁
  simp only [Node.width] at hj₁
  have hc₁ := h₁.prior_old (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) hwf hc
  rw [hpc] at hc₁
  have hj₂ := h₂.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_and hc₁ hj₁] at hj₂
  have hext := h₁.2.1.trans h₂.2.1
  rw [valueIn_mux, valueIn_mux, hj₂, Netlist.prior_extends hwf hext hx₂,
    Netlist.prior_extends hwf hext he, hpc, htv]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases C' with rfl | rfl <;> simp

/-- `Mux(c, t, Mux(c, y₁, y₂))` is `Mux(c, t, y₂)`. -/
theorem else_same_adds (hwf : b.Wf) (hwe : b.width e = w) {we y₁ y₂ : Nat}
    (hg : b.get e = .gate .mux we [c, y₁, y₂]) (h : b.Adds (.gate .mux w [c, t, y₂]) j b₁) :
    b.Adds (.gate .mux w [c, t, e]) j b₁ := by
  refine h.of_eq rfl fun O leaves R env resets => ?_
  have hwe' := width_get hg
  simp only [Node.width] at hwe'
  rw [hwe] at hwe'
  subst hwe'
  have hev := prior_get O leaves R env resets hwf e
  rw [hg, valueIn_mux] at hev
  rw [valueIn_mux, valueIn_mux, hev]
  split <;> simp_all

/-- `Mux(c, t, Mux(c', t, y₂))` is `Mux(c ∨ c', t, y₂)`. -/
theorem else_or_adds (hwf : b.Wf) (ht : t < b.nodes.size) (hwc : b.width c = 1)
    (hwe : b.width e = w) (hwc' : b.width c' = 1) {we y₂ : Nat} (hy₂ : y₂ < b.nodes.size)
    (hg : b.get e = .gate .mux we [c', t, y₂]) (h₁ : b.Adds (.gate .or 1 [c, c']) j b₁)
    (h₂ : b₁.Adds (.gate .mux w [j, t, y₂]) i b') : b.Adds (.gate .mux w [c, t, e]) i b' := by
  refine h₁.trans h₂ rfl fun O leaves R env resets => ?_
  have hwe' := width_get hg
  simp only [Node.width] at hwe'
  rw [hwe] at hwe'
  subst hwe'
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨C', hpc'⟩ := prior_bv O leaves R env resets b hwc'
  have hev := prior_get O leaves R env resets hwf e
  rw [hg, valueIn_mux, hpc'] at hev
  have hj := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_or hpc hpc'] at hj
  rw [valueIn_mux, valueIn_mux, hj, h₁.prior_old hwf ht, h₁.prior_old hwf hy₂, hpc, hev]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases C' with rfl | rfl <;> simp

/-- `Mux(c, t, Mux(c', y₁, t))` is `Mux(c ∨ ¬c', t, y₁)`. -/
theorem else_ornot_adds (hwf : b.Wf) (hc : c < b.nodes.size) (ht : t < b.nodes.size)
    (hwc : b.width c = 1) (hwe : b.width e = w) (hwc' : b.width c' = 1) {we y₁ : Nat}
    (hy₁ : y₁ < b.nodes.size) (hg : b.get e = .gate .mux we [c', y₁, t])
    (h₁ : b.Adds (.gate .not 1 [c']) j₁ b₁) (h₂ : b₁.Adds (.gate .or 1 [c, j₁]) j₂ b₂)
    (h₃ : b₂.Adds (.gate .mux w [j₂, t, y₁]) i b') : b.Adds (.gate .mux w [c, t, e]) i b' := by
  refine Builder.Adds.of_ext (h₁.2.1.trans h₂.2.1) h₃ rfl fun O leaves R env resets => ?_
  have hwe' := width_get hg
  simp only [Node.width] at hwe'
  rw [hwe] at hwe'
  subst hwe'
  obtain ⟨C, hpc⟩ := prior_bv O leaves R env resets b hwc
  obtain ⟨C', hpc'⟩ := prior_bv O leaves R env resets b hwc'
  have hev := prior_get O leaves R env resets hwf e
  rw [hg, valueIn_mux, hpc'] at hev
  have hj₁ := h₁.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_not hpc'] at hj₁
  simp only [Node.width] at hj₁
  have hc₁ := h₁.prior_old (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets) hwf hc
  rw [hpc] at hc₁
  have hj₂ := h₂.prior (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
  rw [valueIn_or hc₁ hj₁] at hj₂
  have hext := h₁.2.1.trans h₂.2.1
  rw [valueIn_mux, valueIn_mux, hj₂, Netlist.prior_extends hwf hext ht,
    Netlist.prior_extends hwf hext hy₁, hpc, hev]
  rcases bv1_cases C with rfl | rfl <;> rcases bv1_cases C' with rfl | rfl <;> simp

end Koika

/-- The rules of a Boolean choice. -/
theorem muxBool_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {c t e : Nat} (hc : c < b.nodes.size) (ht : t < b.nodes.size) (he : e < b.nodes.size)
    (hwc : b.width c = 1) (hwt : b.width t = 1) (hwe : b.width e = 1) {k : StateM Builder Nat}
    (hk : Holds k b (b.Adds (.gate .mux 1 [c, t, e]))) :
    Holds (muxBool s b c t e k) b (b.Adds (.gate .mux 1 [c, t, e])) := by
  unfold muxBool
  split
  · rename_i hvt hve
    exact Holds.pure.mpr (bool_10_adds hwf hc hwc hwt hwe hvt hve)
  · rename_i hvt hve
    exact Holds.add hs hwf (args1 hc) fun j b₁ h => bool_01_adds hwf hwc hwt hwe hvt hve h
  · rename_i hvt _
    exact Holds.add hs hwf (args2 hc he) fun j b₁ h => bool_1x_adds hwf hwc hwt hwe hvt h
  · rename_i hve _
    exact Holds.add hs hwf (args2 hc ht) fun j b₁ h => bool_x0_adds hwf hwc hwt hwe hve h
  · rename_i hvt _ _
    refine Holds.add_then hs hwf (args1 hc) fun j b₁ h₁ => ?_
    exact Holds.add hs h₁.1 (args2 h₁.2.2.1 (h₁.lt he)) fun i b' h₂ =>
      bool_0x_adds hwf he hwc hwt hwe hvt h₁ h₂
  · rename_i hve _ _
    refine Holds.add_then hs hwf (args1 hc) fun j b₁ h₁ => ?_
    exact Holds.add hs h₁.1 (args2 h₁.2.2.1 (h₁.lt ht)) fun i b' h₂ =>
      bool_x1_adds hwf ht hwc hwt hwe hve h₁ h₂
  · split
    · rename_i htc
      simp only [beq_iff_eq] at htc
      subst htc
      exact Holds.add hs hwf (args2 ht he) fun j b₁ h => bool_tc_adds hwt hwe h
    split
    · rename_i hec
      simp only [beq_iff_eq] at hec
      subst hec
      exact Holds.add hs hwf (args2 he ht) fun j b₁ h => bool_ec_adds hwe hwt h
    simp only []
    split
    · rename_i wt p q hg
      split
      · rename_i hcnd
        simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at hcnd
        obtain ⟨⟨hpq, hwp⟩, hwq⟩ := hcnd
        have hpqa := get_args hwf hg
        simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
          forall_eq] at hpqa
        refine Holds.add_then (X := .gate .and 1 [c, if (p == e) = true then q else p]) hs hwf
          (args2 hc (by split <;> first | exact hpqa.2 | exact hpqa.1)) fun j b₁ h₁ => ?_
        simp only [beq_iff_eq] at h₁
        exact Holds.add hs h₁.1 (args2 (h₁.lt he) h₁.2.2.1) fun i b' h₂ =>
          bool_or_adds hwf he hwc hwt hwe hg hpq hwp hwq h₁ h₂
      · exact hk
    · exact hk

/-- Kôika's rules for a choice in the true branch. -/
theorem muxInThen_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {w c t e : Nat} (hc : c < b.nodes.size) (he : e < b.nodes.size)
    (hwc : b.width c = 1) (hwt : b.width t = w) {k : StateM Builder Nat}
    (hk : Holds k b (b.Adds (.gate .mux w [c, t, e]))) :
    Holds (muxInThen s b w c t e k) b (b.Adds (.gate .mux w [c, t, e])) := by
  unfold muxInThen
  simp only []
  split
  · rename_i wt c' x₁ x₂ hg
    have ha := get_args hwf hg
    simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
      forall_eq] at ha
    split
    · rename_i h
      simp only [beq_iff_eq] at h
      subst h
      exact Holds.add hs hwf (args3 hc ha.2.1 he) fun j b₁ h => then_same_adds hwf hwt hg h
    split
    · rename_i h
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨rfl, hwc'⟩ := h
      refine Holds.add_then hs hwf (args2 hc ha.1) fun j b₁ h₁ => ?_
      exact Holds.add hs h₁.1 (args3 h₁.2.2.1 (h₁.lt ha.2.1) (h₁.lt ha.2.2)) fun i b' h₂ =>
        then_and_adds hwf ha.2.2 hwc hwt hwc' ha.2.1 hg h₁ h₂
    split
    · rename_i h
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨rfl, hwc'⟩ := h
      refine Holds.add_then hs hwf (args1 ha.1) fun j₁ b₁ h₁ => ?_
      refine Holds.add_then hs h₁.1 (args2 (h₁.lt hc) h₁.2.2.1) fun j₂ b₂ h₂ => ?_
      exact Holds.add hs h₂.1 (args3 h₂.2.2.1 (h₂.lt (h₁.lt ha.2.2)) (h₂.lt (h₁.lt ha.2.1)))
        fun i b' h₃ => then_andnot_adds hwf hc ha.2.1 hwc hwt hwc' ha.2.2 hg h₁ h₂ h₃
    exact hk
  · exact hk

/-- Kôika's rules for a choice in the false branch. -/
theorem muxInElse_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {w c t e : Nat} (hc : c < b.nodes.size) (ht : t < b.nodes.size)
    (hwc : b.width c = 1) (hwe : b.width e = w) {k : StateM Builder Nat}
    (hk : Holds k b (b.Adds (.gate .mux w [c, t, e]))) :
    Holds (muxInElse s b w c t e k) b (b.Adds (.gate .mux w [c, t, e])) := by
  unfold muxInElse
  simp only []
  split
  · rename_i we c' y₁ y₂ hg
    have ha := get_args hwf hg
    simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
      forall_eq] at ha
    split
    · rename_i h
      simp only [beq_iff_eq] at h
      subst h
      exact Holds.add hs hwf (args3 hc ht ha.2.2) fun j b₁ h => else_same_adds hwf hwe hg h
    split
    · rename_i h
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨rfl, hwc'⟩ := h
      refine Holds.add_then hs hwf (args2 hc ha.1) fun j b₁ h₁ => ?_
      exact Holds.add hs h₁.1 (args3 h₁.2.2.1 (h₁.lt ha.2.1) (h₁.lt ha.2.2)) fun i b' h₂ =>
        else_or_adds hwf ha.2.1 hwc hwe hwc' ha.2.2 hg h₁ h₂
    split
    · rename_i h
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨rfl, hwc'⟩ := h
      refine Holds.add_then hs hwf (args1 ha.1) fun j₁ b₁ h₁ => ?_
      refine Holds.add_then hs h₁.1 (args2 (h₁.lt hc) h₁.2.2.1) fun j₂ b₂ h₂ => ?_
      exact Holds.add hs h₂.1 (args3 h₂.2.2.1 (h₂.lt (h₁.lt ha.2.2)) (h₂.lt (h₁.lt ha.2.1)))
        fun i b' h₃ => else_ornot_adds hwf hc ha.2.2 hwc hwe hwc' ha.2.1 hg h₁ h₂ h₃
    exact hk
  · exact hk

/-- The rules of a choice. -/
theorem muxRules_holds {s : Node → StateM Builder Nat} (hs : Adder s) {b : Builder} (hwf : b.Wf)
    {w c t e : Nat} (hc : c < b.nodes.size) (ht : t < b.nodes.size) (he : e < b.nodes.size) :
    Holds (muxRules s b (.gate .mux w [c, t, e]) w c t e) b (b.Adds (.gate .mux w [c, t, e])) := by
  unfold muxRules
  split
  · rename_i hw
    obtain ⟨hwc, hwt, hwe⟩ := hw
    split
    · rename_i hte
      simp only [beq_iff_eq] at hte
      subst hte
      exact Holds.pure.mpr (mux_same_adds hwf ht hwt)
    split
    · rename_i v hv
      exact Holds.pure.mpr (mux_const_adds hwf ht he hwc hwt hwe hv)
    simp only []
    have hk := muxInThen_holds hs hwf hc he hwc hwt (muxInElse_holds hs hwf hc ht hwc hwe
      (Holds.add (X := .gate .mux w [c, t, e]) insert_adder hwf (args3 hc ht he) fun _ _ h => h))
    split
    · rename_i hw1
      subst hw1
      exact muxBool_holds hs hwf hc ht he hwc hwt hwe hk
    · exact hk
  · exact Holds.add insert_adder hwf (args3 hc ht he) fun _ _ h => h

/-- A node of width 0 is the constant `0`. -/
theorem width_zero_adds {b b₁ : Builder} {n : Node} {j : Nat} (hw : n.width = 0)
    (h : b.Adds (.const 0 0) j b₁) : b.Adds n j b₁ := by
  refine h.of_eq hw.symm fun O leaves R env resets => ?_
  have := Node.value_lt (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
    (Netlist.prior O leaves R env resets b.nodes) n
  rw [hw, Nat.pow_zero, Nat.lt_one_iff] at this
  unfold Node.valueIn
  rw [this]
  rfl

/-- A constant is truncated to its width. -/
theorem const_adds {b b₁ : Builder} {w v j : Nat} (h : b.Adds (.const w (v % 2 ^ w)) j b₁) :
    b.Adds (.const w v) j b₁ :=
  h.of_eq rfl fun O leaves R env resets => by
    simp [Node.valueIn, Node.value]

/-! ## Soundness -/

/-- Every rule of `simplify` gives a node of the node's width and value:
by induction on the fuel, the nodes a rule builds being added by
`simplify` with less. -/
theorem simplify_adder : ∀ fuel, Adder (simplify fuel)
  | 0 => fun _ _ _ _ hwf hn h => insert_adds hwf hn h
  | fuel + 1 => fun b n i b' hwf hn h => by
    have ih := simplify_adder fuel
    suffices hh : Holds (simplify (fuel + 1) n) b (b.Adds n) from hh i b' h
    unfold simplify
    rw [Holds.bind, Holds.get]
    split
    · rename_i hw
      exact Holds.add insert_adder hwf args_const fun j b₁ h => width_zero_adds hw h
    · rename_i hw
      split
      · exact Holds.add insert_adder hwf args_const fun j b₁ h => const_adds h
      · simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp,
          forall_eq] at hn
        exact muxRules_holds ih hwf hn.1 hn.2.1 hn.2.2
      · exact gateRules_holds ih hwf hw hn
      · exact Holds.add insert_adder hwf hn fun _ _ h => h

/-- `simplify` is sound, whatever its fuel. -/
theorem simplify_sound (fuel : Nat) : MkSound (simplify fuel) := (simplify_adder fuel).sound

/-- `mkNode`, the emitter's way of adding a node, is sound. -/
theorem mkNode_sound : MkSound mkNode := simplify_sound 4

end Tuna.Verilog
