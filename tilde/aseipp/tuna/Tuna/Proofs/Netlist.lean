-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Netlist
public import Tuna.Proofs.Circuit

/-!
# What the emitter's netlist means

The semantics of the untyped netlist the SystemVerilog emitter builds
(`Tuna.Backend.Netlist`), against which its conversion of circuits and
its peephole rules are proved: the value of a node from the values of the
nodes before it, the leaves' states, the environment and the resets
(`Node.value`), the values of every node of a netlist in order
(`Netlist.values`), what a netlist under construction must satisfy
(`Builder.Wf`), that a netlist only grows (`Builder.Extends`), and what a
way of adding a node must do to be sound (`MkSound`: the node added
evaluates to what the node would, and nothing before it changes), which
`insert` does trivially and `simplify` by its rules
(`Tuna.Proofs.NetlistRules`), so that the conversion of circuits is
correct for any sound way of adding nodes (`Tuna.Proofs.NetlistBuild`).

Values are natural numbers below `2 ^ width`, the width being the node's
own: a typed circuit's value is `(c.eval …).toNat`, and a gate's value is
`fold`, the IR's operators on the operands as `BitVec`s of the widths the
node says.
-/

@[expose] public section

namespace Tuna.Verilog

/-! ## The values of leaves, as the netlist names them -/

/-- A register leaf's value, or a reset level's, as a natural number (the
level as `0` or `1`, as a read of it gives it); `0` for another leaf. -/
def Leaf.regVal (O : Oracle) : {J : Interface} → (l : Leaf J) → l.State O → Nat
  | _, .reg _, R => R.toNat
  | _, .rst _ _, R => (BitVec.ofBool R).toNat
  | _, _, _ => 0

/-- A memory leaf's entry at the address `a`, as a natural number; `0`
for another leaf. -/
def Leaf.memVal (O : Oracle) : {J : Interface} → (l : Leaf J) → l.State O → Nat → Nat
  | _, .mem m, R, a => (R (BitVec.ofNat m.addr a)).toNat
  | _, _, _, _ => 0

/-- Value method `m` of an extern leaf on the argument `a`, as
`Leaf.value` gives it, as a natural number; `0` for another leaf or a
method past the interface. -/
def Leaf.extVal (O : Oracle) : {J : Interface} → (l : Leaf J) → l.State O → Nat → Nat → Nat
  | _, .extern e J args, R, m, a =>
    if h : m < J.values.length then
      ((Leaf.extern e J args).value O R ⟨m, h⟩ (BitVec.ofNat _ a)).toNat
    else 0
  | _, _, _, _, _ => 0

/-- Whether action method `m` of an extern leaf accepts the argument `a`
(`Leaf.ready`), as `0` or `1`; `0` for another leaf or a method past the
interface. -/
def Leaf.extReadyVal (O : Oracle) : {J : Interface} → (l : Leaf J) → l.State O → Nat → Nat → Nat
  | _, .extern e J args, R, m, a =>
    if h : m < J.actions.length then
      if (Leaf.extern e J args).ready O R ⟨m, h⟩ (BitVec.ofNat _ a) then 1 else 0
    else 0
  | _, _, _, _, _ => 0

/-! ## The value of a node -/

/-- The value of a node, given the width and the value of each node
before it (`prior`; `(0, 0)` for a position past them): a constant,
truncated to its width; a multiplexer by the low bit of its condition,
truncated to its width; any other gate by `fold`, the IR's own operators
on its operands, or `0` where `fold` has nothing (widths that are not an
operator's, which a gate made from a typed circuit never has); a leaf
read as `Circuit.eval` reads it; an input as the environment gives it.
Every value is below `2 ^ width`: a leaf read or an input is truncated to
the node's width, as a wire of that width is, which changes nothing when
the width is the leaf's (as in a netlist made from typed circuits) and
lets a rule replace a node by an operand of its width (`x & x` by `x`)
whatever the leaves are. -/
def Node.value {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (prior : Nat → Nat × Nat) : Node → Nat
  | .const w v => v % 2 ^ w
  | .gate op w args =>
    match op, args with
    | .mux, [c, t, e] => (if (prior c).2 % 2 = 1 then (prior t).2 else (prior e).2) % 2 ^ w
    | _, _ => (fold op w (args.map prior)).getD 0
  | .reg j w => if h : j < S.length then Leaf.regVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) % 2 ^ w else 0
  | .memRead j w a =>
    if h : j < S.length then Leaf.memVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) (prior a).2 % 2 ^ w else 0
  | .extValue j m w a =>
    if h : j < S.length then Leaf.extVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) m (prior a).2 % 2 ^ w else 0
  | .extReady j m a =>
    if h : j < S.length then Leaf.extReadyVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) m (prior a).2 else 0
  | .inputArg m w => if h : m < I.values.length then (env.values ⟨m, h⟩).toNat % 2 ^ w else 0
  | .inputEn m =>
    if h : m < I.actions.length then (if (env.actions ⟨m, h⟩).isSome then 1 else 0) else 0
  | .inputActArg m w =>
    if h : m < I.actions.length then ((env.actions ⟨m, h⟩).getD 0).toNat % 2 ^ w else 0
  | .inputReset rs => if resets rs then 1 else 0

/-- The values of the nodes of a netlist, in order, each from the widths
and values of the nodes before it (`Node.value`). -/
def Netlist.values {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (nodes : Array Node) : Array Nat :=
  nodes.foldl
    (fun vals n =>
      vals.push (n.value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))
    #[]

/-- The width and the value of the node at position `a` of a netlist,
`(0, 0)` past the end: what a node added to it reads of its operands. -/
def Netlist.prior {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (nodes : Array Node) (a : Nat) : Nat × Nat :=
  ((nodes[a]?.map Node.width).getD 0, (Netlist.values O leaves R env resets nodes)[a]?.getD 0)

/-- The value the node `n` has when added to the netlist `nodes`
(`Node.value` of its operands there). -/
def Node.valueIn {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (nodes : Array Node) (n : Node) : Nat :=
  n.value O leaves R env resets (Netlist.prior O leaves R env resets nodes)

/-! ## Netlists under construction -/

namespace Builder

/-- A netlist under construction is well formed when its index says
where each node is, and every node comes after its operands. -/
def Wf (b : Builder) : Prop :=
  (∀ (n : Node) (i : Nat), b.index[n]? = some i → b.nodes[i]? = some n) ∧
    ∀ i (n : Node), b.nodes[i]? = some n → ∀ a ∈ n.args, a < i

/-- `b'` has every node of `b` at the same position: a netlist only
grows. -/
def Extends (b b' : Builder) : Prop :=
  b.nodes.size ≤ b'.nodes.size ∧ ∀ i, i < b.nodes.size → b'.nodes[i]? = b.nodes[i]?

end Builder

/-- A way of adding a node to a netlist is sound when, from a well-formed
netlist and a node whose operands are in it, it gives a well-formed
netlist that extends it and the position of a node that, on every state,
environment and resets, has the value the node would have had added as it
is (`Node.valueIn`). `insert` is sound, and so is `simplify` by its rules
(`Tuna.Proofs.NetlistRules`). -/
def MkSound (mk : Node → StateM Builder Nat) : Prop :=
  ∀ (b : Builder) (n : Node) (i : Nat) (b' : Builder), b.Wf → (∀ a ∈ n.args, a < b.nodes.size) →
    (mk n).run b = (i, b') →
    b'.Wf ∧ b.Extends b' ∧ i < b'.nodes.size ∧
      ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
        (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
        (Netlist.values O leaves R env resets b'.nodes)[i]?.getD 0 =
          n.valueIn O leaves R env resets b.nodes

/-! ## Basic facts -/

-- The rules compare nodes with `==`, and the index finds a node by it.
deriving instance ReflBEq, LawfulBEq for Op
deriving instance ReflBEq, LawfulBEq for Node

/-- The values of the nodes `xs`, the widths of operands read from
`nodes`: `Netlist.values` is `valuesWith nodes nodes`, and the values of
a prefix of a netlist are those of the prefix (`values_extends`). -/
def Netlist.valuesWith {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (nodes xs : Array Node) : Array Nat :=
  xs.foldl
    (fun vals n =>
      vals.push (n.value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))
    #[]

section Basic

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

/-- A node's value reads `prior` at its operands only. -/
theorem Node.value_congr {p p' : Nat → Nat × Nat} {n : Node} (h : ∀ a ∈ n.args, p a = p' a) :
    n.value O leaves R env resets p = n.value O leaves R env resets p' := by
  cases n with
  | gate op w args =>
    simp only [Node.args] at h
    simp only [Node.value]
    split
    · simp_all
    · rw [List.map_congr_left h]
  | _ => simp_all [Node.value, Node.args]

/-- `fold` gives a value of the result's width. -/
theorem fold_lt {op : Op} {w : Nat} {args : List (Nat × Nat)} {v : Nat}
    (h : fold op w args = some v) : v < 2 ^ w := by
  unfold fold at h
  simp only at h
  split at h <;> (repeat' split at h) <;> (try simp only [reduceCtorEq] at h) <;>
    (obtain rfl := Option.some.inj h; subst_vars; exact BitVec.isLt _)

theorem Leaf.extReadyVal_lt {J : Interface} (l : Leaf J) (s : l.State O) (m a : Nat) :
    Leaf.extReadyVal O l s m a < 2 := by
  unfold Leaf.extReadyVal
  split <;> (repeat' split) <;> decide

/-- Every value is below `2 ^ width`. -/
theorem Node.value_lt (p : Nat → Nat × Nat) (n : Node) :
    n.value O leaves R env resets p < 2 ^ n.width := by
  cases n with
  | gate op w args =>
    simp only [Node.value, Node.width]
    split
    · exact Nat.mod_lt _ (Nat.two_pow_pos _)
    · cases h : fold op w (args.map p) with
      | none => exact Nat.two_pow_pos _
      | some v => exact fold_lt h
  | _ =>
    simp only [Node.value, Node.width]
    (repeat' split) <;> first
      | exact Nat.mod_lt _ (Nat.two_pow_pos _)
      | exact Nat.two_pow_pos _
      | exact Leaf.extReadyVal_lt _ _ _ _
      | decide

theorem Netlist.valuesWith_size (nodes xs : Array Node) :
    (Netlist.valuesWith O leaves R env resets nodes xs).size = xs.size := by
  unfold Netlist.valuesWith
  exact Array.foldl_induction (fun i (vals : Array Nat) => vals.size = i) rfl
    (fun _ _ h => by simp [h])

theorem Netlist.values_size (nodes : Array Node) :
    (Netlist.values O leaves R env resets nodes).size = nodes.size :=
  Netlist.valuesWith_size nodes nodes

/-- The value of node `i` of `xs`, from the values before it, when it and
the nodes before it read earlier nodes only. -/
theorem Netlist.valuesWith_getElem? (nodes xs : Array Node) (i : Nat) (hi : i < xs.size)
    (ho : ∀ k (h : k ≤ i), ∀ a ∈ (xs[k]'(Nat.lt_of_le_of_lt h hi)).args, a < k) :
    (Netlist.valuesWith O leaves R env resets nodes xs)[i]? =
      some (xs[i].value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0,
          (Netlist.valuesWith O leaves R env resets nodes xs)[a]?.getD 0)) := by
  have key := Array.foldl_induction (as := xs)
    (fun i (vals : Array Nat) => vals.size = i ∧ ∀ j (hj : j < i) (hjx : j < xs.size),
      (∀ k (h : k ≤ j), ∀ a ∈ (xs[k]'(Nat.lt_of_le_of_lt h hjx)).args, a < k) →
      vals[j]? = some (xs[j].value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))
    (init := #[]) ⟨rfl, fun _ h => absurd h (Nat.not_lt_zero _)⟩
    (f := fun vals n =>
      vals.push (n.value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))
    (by
      intro i vals ⟨hs, ih⟩
      refine ⟨by simp [hs], fun j hj hjx hord => ?_⟩
      have hpush : ∀ a, a < vals.size → (vals.push (xs[i].value O leaves R env resets fun a =>
          ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))[a]? = vals[a]? := fun a ha => by
        rw [Array.getElem?_push]
        simp only [Nat.ne_of_lt ha, ↓reduceIte]
      by_cases hji : j = i.val
      · subst hji
        simp only [Array.getElem?_push, hs, ↓reduceIte, Option.some.injEq]
        refine Node.value_congr fun a ha => ?_
        have := hord i.val (Nat.le_refl _) a ha
        simp only [Nat.ne_of_lt this, ↓reduceIte]
      · have hj' : j < i.val := by omega
        rw [hpush j (by omega), ih j hj' hjx hord]
        congr 1
        refine Node.value_congr fun a ha => ?_
        have := hord j (Nat.le_refl _) a ha
        rw [hpush a (by omega)])
  exact key.2 i hi hi ho

/-- The width of node `a` of a netlist, as `Netlist.prior` reads it, is
the builder's. -/
theorem Netlist.width_eq (b : Builder) (a : Nat) :
    (b.nodes[a]?.map Node.width).getD 0 = b.width a := by
  unfold Builder.width Builder.get
  cases b.nodes[a]? <;> rfl

/-- The value of node `i` of a netlist whose nodes up to `i` read earlier
nodes only is its value from the nodes before it. -/
theorem Netlist.values_getElem? {nodes : Array Node} {i : Nat} {n : Node}
    (hn : nodes[i]? = some n)
    (ho : ∀ k, k ≤ i → ∀ (m : Node), nodes[k]? = some m → ∀ a ∈ m.args, a < k) :
    (Netlist.values O leaves R env resets nodes)[i]? =
      some (n.valueIn O leaves R env resets nodes) := by
  have hi : i < nodes.size := by
    rcases Array.getElem?_eq_some_iff.mp hn with ⟨h, _⟩
    exact h
  have hn' : nodes[i] = n := by
    rcases Array.getElem?_eq_some_iff.mp hn with ⟨_, h⟩
    exact h
  have := Netlist.valuesWith_getElem? (O := O) (leaves := leaves) (R := R) (env := env)
    (resets := resets) nodes nodes i hi
    (fun k hk a ha => ho k hk _ (Array.getElem?_eq_getElem _) a ha)
  rw [hn'] at this
  exact this

/-- Every value is below `2 ^ width` of its node. -/
theorem Netlist.prior_lt (nodes : Array Node) (a : Nat) :
    (Netlist.prior O leaves R env resets nodes a).2 <
      2 ^ (Netlist.prior O leaves R env resets nodes a).1 := by
  unfold Netlist.prior Netlist.values
  have key := Array.foldl_induction (as := nodes)
    (fun i (vals : Array Nat) => vals.size = i ∧ ∀ j (hj : j < i) (hjx : j < nodes.size),
      vals[j]? = some (vals[j]?.getD 0) ∧ vals[j]?.getD 0 < 2 ^ nodes[j].width)
    (init := #[]) ⟨rfl, fun _ h => absurd h (Nat.not_lt_zero _)⟩
    (f := fun vals n =>
      vals.push (n.value O leaves R env resets fun a =>
        ((nodes[a]?.map Node.width).getD 0, vals[a]?.getD 0)))
    (by
      intro i vals ⟨hs, ih⟩
      refine ⟨by simp [hs], fun j hj hjx => ?_⟩
      rw [Array.getElem?_push]
      by_cases hji : j = i.val
      · subst hji
        simp only [hs, ↓reduceIte, Option.getD_some, true_and]
        exact Node.value_lt _ _
      · simp only [hs, hji, ↓reduceIte]
        exact ih j (by omega) hjx)
  cases h : nodes[a]? with
  | none =>
    have : ¬ a < nodes.size := fun h' => by simp [h'] at h
    simp only [Option.map_none, Option.getD_none]
    rw [Array.getElem?_eq_none (by rw [key.1]; omega)]
    decide
  | some n =>
    rcases Array.getElem?_eq_some_iff.mp h with ⟨ha, rfl⟩
    simp only [Option.map_some, Option.getD_some]
    exact (key.2 a ha ha).2

/-- Every value of a netlist is below `2 ^ width` of its node. -/
theorem Netlist.values_lt (nodes : Array Node) (i : Nat) :
    (Netlist.values O leaves R env resets nodes)[i]?.getD 0 <
      2 ^ ((nodes[i]?.map Node.width).getD 0) :=
  Netlist.prior_lt nodes i

/-- The widths that a netlist's values read agree on the nodes `xs`
reads, so do the values. -/
theorem Netlist.valuesWith_congr {nodes nodes' xs : Array Node}
    (hw : ∀ a, a < xs.size → nodes'[a]?.map Node.width = nodes[a]?.map Node.width)
    (ho : ∀ k (m : Node), xs[k]? = some m → ∀ a ∈ m.args, a < k) :
    Netlist.valuesWith O leaves R env resets nodes' xs =
      Netlist.valuesWith O leaves R env resets nodes xs := by
  apply Array.ext_getElem?
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
    by_cases hi : i < xs.size
    · have hord : ∀ k (h : k ≤ i), ∀ a ∈ (xs[k]'(Nat.lt_of_le_of_lt h hi)).args, a < k :=
        fun k _ a ha => ho k _ (Array.getElem?_eq_getElem _) a ha
      rw [Netlist.valuesWith_getElem? _ _ i hi hord, Netlist.valuesWith_getElem? _ _ i hi hord]
      congr 1
      refine Node.value_congr fun a ha => ?_
      have := ho i _ (Array.getElem?_eq_getElem hi) a ha
      rw [hw a (by omega), ih a this]
    · rw [Array.getElem?_eq_none (by rw [Netlist.valuesWith_size]; omega),
        Array.getElem?_eq_none (by rw [Netlist.valuesWith_size]; omega)]

/-- A node added to a netlist whose nodes read earlier nodes only, on
operands in it, has the value `Node.valueIn`, and the others keep
theirs. -/
theorem Netlist.values_push {nodes : Array Node} {n : Node}
    (ho : ∀ k (m : Node), nodes[k]? = some m → ∀ a ∈ m.args, a < k)
    (hn : ∀ a ∈ n.args, a < nodes.size) :
    Netlist.values O leaves R env resets (nodes.push n) =
      (Netlist.values O leaves R env resets nodes).push (n.valueIn O leaves R env resets nodes) := by
  have hw : ∀ a, a < nodes.size → (nodes.push n)[a]?.map Node.width = nodes[a]?.map Node.width :=
    fun a ha => by rw [Array.getElem?_push]; simp only [Nat.ne_of_lt ha, ↓reduceIte]
  have hc := Netlist.valuesWith_congr (O := O) (leaves := leaves) (R := R) (env := env)
    (resets := resets) hw ho
  show Netlist.valuesWith O leaves R env resets (nodes.push n) (nodes.push n) = _
  unfold Netlist.valuesWith at hc ⊢
  rw [Array.foldl_push, hc]
  congr 1
  refine Node.value_congr fun a ha => ?_
  unfold Netlist.prior
  rw [hw a (hn a ha)]
  rfl

end Basic

namespace Builder

theorem Extends.refl (b : Builder) : b.Extends b := ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Extends.trans {b₁ b₂ b₃ : Builder} (h₁ : b₁.Extends b₂) (h₂ : b₂.Extends b₃) :
    b₁.Extends b₃ :=
  ⟨Nat.le_trans h₁.1 h₂.1, fun i hi => by rw [h₂.2 i (Nat.lt_of_lt_of_le hi h₁.1), h₁.2 i hi]⟩

theorem Extends.width {b b' : Builder} (h : b.Extends b') {a : Nat} (ha : a < b.nodes.size) :
    b'.width a = b.width a := by
  unfold Builder.width Builder.get
  rw [h.2 a ha]

end Builder

section Extends

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

/-- A netlist that extends one whose nodes read earlier nodes only has the
same values at the nodes of that one. -/
theorem Netlist.values_extends {b b' : Builder} (hwf : b.Wf) (h : b.Extends b') :
    ∀ i, i < b.nodes.size →
      (Netlist.values O leaves R env resets b'.nodes)[i]? =
        (Netlist.values O leaves R env resets b.nodes)[i]? := by
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
    intro hi
    have hn := Array.getElem?_eq_getElem hi
    have ho : ∀ k, k ≤ i → ∀ (m : Node), b.nodes[k]? = some m → ∀ a ∈ m.args, a < k :=
      fun k _ m hm => hwf.2 k m hm
    have ho' : ∀ k, k ≤ i → ∀ (m : Node), b'.nodes[k]? = some m → ∀ a ∈ m.args, a < k :=
      fun k hk m hm => hwf.2 k m (by rw [← h.2 k (by omega)]; exact hm)
    rw [Netlist.values_getElem? hn ho, Netlist.values_getElem? (by rw [h.2 i hi]; exact hn) ho']
    congr 1
    refine Node.value_congr fun a ha => ?_
    have := hwf.2 i _ hn a ha
    unfold Netlist.prior
    rw [h.2 a (by omega), ih a this (by omega)]

/-- The prior of an operand of a netlist is that of any netlist extending
it. -/
theorem Netlist.prior_extends {b b' : Builder} (hwf : b.Wf) (h : b.Extends b') {a : Nat}
    (ha : a < b.nodes.size) :
    Netlist.prior O leaves R env resets b'.nodes a = Netlist.prior O leaves R env resets b.nodes a := by
  unfold Netlist.prior
  rw [h.2 a ha, Netlist.values_extends hwf h a ha]

end Extends

/-- What a way of adding nodes gives, from a builder `b` and a node `n`:
a well-formed builder `b'` extending `b`, and a position in it of the
node's width with the value the node would have. -/
def Builder.Adds (b : Builder) (n : Node) (i : Nat) (b' : Builder) : Prop :=
  b'.Wf ∧ b.Extends b' ∧ i < b'.nodes.size ∧ b'.width i = n.width ∧
    ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      (Netlist.values O leaves R env resets b'.nodes)[i]?.getD 0 =
        n.valueIn O leaves R env resets b.nodes

theorem Builder.Adds.sound {b : Builder} {n : Node} {i : Nat} {b' : Builder} (h : b.Adds n i b') :
    b'.Wf ∧ b.Extends b' ∧ i < b'.nodes.size ∧
      ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
        (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
        (Netlist.values O leaves R env resets b'.nodes)[i]?.getD 0 =
          n.valueIn O leaves R env resets b.nodes :=
  ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.2⟩

theorem insert_run (n : Node) (b : Builder) :
    (insert n).run b = match b.index[n]? with
      | some i => (i, b)
      | none => (b.nodes.size, { b with nodes := b.nodes.push n, index := b.index.insert n b.nodes.size }) := by
  simp only [insert, bind, StateT.bind, get, getThe, MonadStateOf.get, StateT.get, pure,
    set, MonadStateOf.set, StateT.run]
  cases b.index[n]? <;> rfl

/-- `insert` adds a node as it is, or finds it. -/
theorem insert_adds {b : Builder} {n : Node} {i : Nat} {b' : Builder} (hwf : b.Wf)
    (hn : ∀ a ∈ n.args, a < b.nodes.size) (h : (insert n).run b = (i, b')) : b.Adds n i b' := by
  rw [insert_run] at h
  split at h
  · rename_i j hj
    obtain ⟨rfl, rfl⟩ := Prod.mk.inj h
    have hi := hwf.1 n _ hj
    refine ⟨hwf, Builder.Extends.refl _, ?_, ?_, fun O leaves R env resets => ?_⟩
    · rcases Array.getElem?_eq_some_iff.mp hi with ⟨h, _⟩
      exact h
    · unfold Builder.width Builder.get
      rw [hi]
      rfl
    · rw [Netlist.values_getElem? hi (fun k _ m hm => hwf.2 k m hm)]
      rfl
  · obtain ⟨rfl, rfl⟩ := Prod.mk.inj h
    refine ⟨⟨fun m j hj => ?_, fun j m hm => ?_⟩, ⟨by simp, fun j hj => ?_⟩, by simp, ?_,
      fun O leaves R env resets => ?_⟩
    · simp only [Std.HashMap.getElem?_insert] at hj
      rw [Array.getElem?_push]
      split at hj
      · rename_i heq
        obtain rfl := eq_of_beq heq
        obtain rfl := Option.some.inj hj
        simp
      · have := hwf.1 m j hj
        have hj' : j < b.nodes.size := (Array.getElem?_eq_some_iff.mp this).1
        simp only [Nat.ne_of_lt hj', ↓reduceIte]
        exact this
    · rw [Array.getElem?_push] at hm
      split at hm
      · subst_vars
        obtain rfl := Option.some.inj hm
        exact hn
      · exact hwf.2 j m hm
    · rw [Array.getElem?_push]
      simp only [Nat.ne_of_lt hj, ↓reduceIte]
    · unfold Builder.width Builder.get
      simp
    · rw [Netlist.values_push (fun k m hm => hwf.2 k m hm) hn, Array.getElem?_push]
      simp only [Netlist.values_size, ↓reduceIte, Option.getD_some]

/-- `insert` is sound. -/
theorem insert_sound : MkSound insert := fun _ _ _ _ hwf hn h => (insert_adds hwf hn h).sound

end Tuna.Verilog
