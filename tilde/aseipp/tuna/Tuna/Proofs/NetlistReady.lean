-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.NetlistDerived

/-!
# The netlist the emitter prints, with the readiness that is 1

The SystemVerilog emitter prints `buildAll`'s netlist specialized
(`Verilog.Built.specialize`, `Verilog.printed`): the readiness of an
instance of a library extern whose actions accept every call, which the
printed module binds to the library's module whose readiness is `1'b1`,
is the constant 1, and every node that reads one is added again by
`mkNode`, after `buildAll`'s nodes, so that the peephole rules see the
constant. This module proves that the specialized netlist computes what
`buildAll`'s does wherever those readinesses are 1 (`ReadyHolds`), and so
that the printed module is the cycle semantics under an oracle whose
instances of those externs accept every call:

- **The copies.** `specializeNodes` copies each node of `buildAll`'s in
  order: a readiness that is 1 becomes the constant, a node none of whose
  operands was copied stays itself, and any other is added by `mkNode` on
  its operands' copies (`Node.value_mapArgs`); each copy reads as its
  node wherever the readinesses are 1 (`specializeNodes_spec`).
- **The roots.** The roots of the leaves, the methods and the rules read
  the copies (`Built.copyIn`), and the derived resets' roots `buildAll`'s
  own nodes (`Built.keepIn`), which the specialized netlist keeps as they
  were: so its settles, which read the derived wires only, are
  `buildAll`'s on every oracle (`Built.specialize_settleAll`,
  `Built.specialize_derivedWires`), and its tick's core is `buildAll`'s
  where the readinesses are 1 (`Built.specialize_stepCore`, …).
- **The printed module.** The plan of the specialized netlist is
  `buildAll`'s plan's tick, outputs and fire expressions
  (`Plan.specialize_step`, …), and the printed theorems follow from
  `buildAll`'s (`Design.printed_ready_step`, …).
-/

@[expose] public section

namespace Tuna.Verilog

/-! ## What the copies must be -/

/-- The readiness of action `k` of leaf `j` is 1, whatever its argument,
wherever `ready j k`, on the state `R` of the leaves. -/
def ReadyHolds (ready : Nat → Nat → Bool) {S : Scope} (O : Oracle)
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O) :
    Prop :=
  ∀ j k a, ready j k = true → ∃ h : j < S.length, Leaf.extReadyVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) k a = 1

/-- What the copies `m` of the first `k` nodes of `nodes` are in the
netlist `b`, which extends `b₀`: each the position of a node of the
original's width that reads as the original wherever the readinesses that
`ready` names are 1. -/
def CopiesSpec (ready : Nat → Nat → Bool) (nodes : Array Node) (b₀ : Builder) (k : Nat)
    (m : Array Nat) (b : Builder) : Prop :=
  b.Wf ∧ b₀.Extends b ∧ m.size = k ∧ ∀ i, i < k →
    m[i]?.getD i < b.nodes.size ∧ b.width (m[i]?.getD i) = ({ nodes } : Builder).width i ∧
    ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      ReadyHolds ready O leaves R →
        Netlist.prior O leaves R env resets b.nodes (m[i]?.getD i) =
          Netlist.prior O leaves R env resets nodes i

/-! ## Nodes on renamed operands -/

section Nodes

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

/-- A gate that is no choice of three operands reads as `fold` says. -/
theorem Node.value_gate_of {p : Nat → Nat × Nat} {op : Op} {w : Nat} {args : List Nat}
    (h : ¬(op = .mux ∧ args.length = 3)) :
    (Node.gate op w args).value O leaves R env resets p = (fold op w (args.map p)).getD 0 := by
  simp only [Node.value]
  split
  · exact absurd ⟨rfl, rfl⟩ h
  · rfl

/-- A node on renamed operands reads, from values that give each renamed
operand the original's, as the node. -/
theorem Node.value_mapArgs {p p' : Nat → Nat × Nat} {m : Nat → Nat} (n : Node)
    (h : ∀ a ∈ n.args, p' (m a) = p a) :
    (n.mapArgs m).value O leaves R env resets p' = n.value O leaves R env resets p := by
  cases n with
  | gate op w args =>
    simp only [Node.args] at h
    have hmap : (args.map m).map p' = args.map p := by
      rw [List.map_map]
      exact List.map_congr_left fun a ha => h a ha
    by_cases hm3 : op = .mux ∧ args.length = 3
    · obtain ⟨rfl, h3⟩ := hm3
      match args, h3, h with
      | [c, t, e], _, h => simp_all [Node.mapArgs, Node.value]
    · have hm3' : ¬(op = .mux ∧ (args.map m).length = 3) := by rw [List.length_map]; exact hm3
      rw [Node.mapArgs, Node.value_gate_of hm3', Node.value_gate_of hm3, hmap]
  | memRead j w a => simp_all [Node.mapArgs, Node.value, Node.args]
  | extValue j k w a => simp_all [Node.mapArgs, Node.value, Node.args]
  | extReady j k a => simp_all [Node.mapArgs, Node.value, Node.args]
  | _ => rfl

end Nodes

theorem Node.width_mapArgs (m : Nat → Nat) (n : Node) : (n.mapArgs m).width = n.width := by
  cases n <;> rfl

theorem Node.args_mapArgs (m : Nat → Nat) (n : Node) : (n.mapArgs m).args = n.args.map m := by
  cases n <;> simp [Node.mapArgs, Node.args]

/-! ## A netlist of given nodes -/

theorem Builder.ofNodes_nodes (nodes : Array Node) : (Builder.ofNodes nodes).nodes = nodes := rfl

/-- `Builder.ofNodes` finds each node at its position. -/
theorem Builder.ofNodes_wf {nodes : Array Node} (h : ({ nodes } : Builder).Wf) :
    (Builder.ofNodes nodes).Wf := by
  refine ⟨?_, h.2⟩
  have key := Array.foldl_induction (as := nodes)
    (fun i (acc : Std.HashMap Node Nat × Nat) =>
      acc.2 = i ∧ ∀ n j, acc.1[n]? = some j → nodes[j]? = some n)
    (init := ({}, 0)) ⟨rfl, fun (n : Node) (j : Nat) hj => by simp at hj⟩
    (f := fun (acc : Std.HashMap Node Nat × Nat) n => (acc.1.insert n acc.2, acc.2 + 1))
    (by
      intro i acc ⟨hs, ih⟩
      refine ⟨by simp [hs], fun n j hj => ?_⟩
      simp only [Std.HashMap.getElem?_insert] at hj
      split at hj
      · rename_i heq
        obtain rfl := eq_of_beq heq
        obtain rfl := Option.some.inj hj
        rw [hs]
        simp
      · exact ih n j hj)
  exact key.2

/-! ## The copies -/

theorem foldlM_range_succ {β : Type} (f : β → Nat → StateM Builder β) (init : β) (n : Nat) :
    (List.range (n + 1)).foldlM f init = (List.range n).foldlM f init >>= fun x => f x n := by
  rw [List.range_succ, List.foldlM_append]
  simp

/-- The copy of one more node keeps `CopiesSpec`. -/
theorem specializeStep_spec {ready : Nat → Nat → Bool} {nodes : Array Node}
    (hwf : ({ nodes } : Builder).Wf) {b₀ : Builder} (h₀ : ({ nodes } : Builder).Extends b₀)
    {k : Nat} (hk : k < nodes.size) {m : Array Nat} {b : Builder}
    (h : CopiesSpec ready nodes b₀ k m b) :
    Holds (specializeStep ready nodes m k) b (CopiesSpec ready nodes b₀ (k + 1)) := by
  obtain ⟨hwfb, hext, hsize, hm⟩ := h
  have h0b := h₀.trans hext
  have hn : nodes[k]? = some nodes[k] := Array.getElem?_eq_getElem hk
  have hget : nodes[k]?.getD (.const 0 0) = nodes[k] := by rw [hn]; rfl
  have hargs : ∀ a ∈ nodes[k].args, a < k := hwf.2 k _ hn
  -- The old copies are where they were.
  have hold : ∀ (m' : Array Nat), m'.size = k + 1 → (∀ i, i < k → m'[i]? = m[i]?) →
      ∀ (b' : Builder), b'.Wf → b.Extends b' → ∀ i, i < k →
        m'[i]?.getD i < b'.nodes.size ∧ b'.width (m'[i]?.getD i) = ({ nodes } : Builder).width i ∧
        ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
          (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
          ReadyHolds ready O leaves R →
            Netlist.prior O leaves R env resets b'.nodes (m'[i]?.getD i) =
              Netlist.prior O leaves R env resets nodes i := by
    intro m' _ hm' b' _ hbb' i hi
    obtain ⟨h1, h2, h3⟩ := hm i hi
    rw [hm' i hi]
    exact ⟨Nat.lt_of_lt_of_le h1 hbb'.1, (hbb'.width h1).trans h2,
      fun O leaves R env resets hR => (Netlist.prior_extends hwfb hbb' h1).trans (h3 O leaves R env resets hR)⟩
  have hX : ∀ a ∈ (if nodes[k].readyIn ready = true then Node.const 1 1
      else nodes[k].mapArgs fun a => m[a]?.getD a).args, a < b.nodes.size := by
    split
    · simp [Node.args]
    · rw [Node.args_mapArgs]
      intro a ha
      obtain ⟨a', ha', rfl⟩ := List.mem_map.mp ha
      exact (hm a' (hargs a' ha')).1
  have hwk : ({ nodes } : Builder).width k = nodes[k].width := by
    unfold Builder.width Builder.get
    simp only [hn]
    rfl
  -- The copy has the node's width and, where the readinesses are 1, its value.
  have hw' : (if nodes[k].readyIn ready = true then Node.const 1 1
      else nodes[k].mapArgs fun a => m[a]?.getD a).width = nodes[k].width := by
    split
    · rename_i hr
      unfold Node.readyIn at hr
      split at hr <;> simp_all [Node.width]
    · exact Node.width_mapArgs _ _
  have hv' : ∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
      (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
      ReadyHolds ready O leaves R →
        (if nodes[k].readyIn ready = true then Node.const 1 1
          else nodes[k].mapArgs fun a => m[a]?.getD a).valueIn O leaves R env resets b.nodes =
            (Netlist.prior O leaves R env resets nodes k).2 := by
    intro _ _ O leaves R env resets hR
    have hp := prior_get O leaves R env resets hwf k
    simp only [Builder.get, hn, Option.getD_some] at hp
    rw [hp]
    split
    · rename_i hr
      unfold Node.readyIn at hr
      split at hr
      · rename_i j k' a hka
        obtain ⟨hj, hv⟩ := hR j k' (Netlist.prior O leaves R env resets nodes a).2 hr
        rw [valueIn_const]
        simp only [Node.valueIn, hka, Node.value, hj, ↓reduceDIte, hv]
        rfl
      · cases hr
    · unfold Node.valueIn
      refine Node.value_mapArgs _ fun a ha => ?_
      exact (hm a (hargs a ha)).2.2 O leaves R env resets hR
  unfold specializeStep
  simp only [hget]
  generalize (if nodes[k].readyIn ready = true then Node.const 1 1
    else nodes[k].mapArgs fun a => m[a]?.getD a) = n' at hX hw' hv'
  split
  · -- the node itself
    refine Holds.pure.mpr ⟨hwfb, hext, by simp [hsize], fun i hi => ?_⟩
    rcases Nat.lt_succ_iff_lt_or_eq.mp hi with hi | rfl
    · exact hold (m.push k) (by simp [hsize]) (fun i hi => by
        rw [Array.getElem?_push]; simp [hsize, Nat.ne_of_lt hi]) b hwfb (Builder.Extends.refl _) i hi
    · have hkm : (m.push i)[i]?.getD i = i := by rw [Array.getElem?_push]; simp [hsize]
      rw [hkm]
      exact ⟨Nat.lt_of_lt_of_le hk h0b.1, h0b.width hk,
        fun O leaves R env resets _ => Netlist.prior_extends hwf h0b hk⟩
  · rw [show (m.push <$> mkNode n' : StateM Builder (Array Nat)) =
      mkNode n' >>= fun i' => pure (m.push i') from rfl]
    rw [Holds.bind]
    refine Holds.add mkNode_adder hwfb hX fun i' b' hadd => ?_
    refine Holds.pure.mpr ⟨hadd.1, hext.trans hadd.2.1, by simp [hsize], fun i hi => ?_⟩
    rcases Nat.lt_succ_iff_lt_or_eq.mp hi with hi | rfl
    · exact hold (m.push i') (by simp [hsize]) (fun i hi => by
        rw [Array.getElem?_push]; simp [hsize, Nat.ne_of_lt hi]) b' hadd.1 hadd.2.1 i hi
    · have hkm : (m.push i')[i]?.getD i = i' := by rw [Array.getElem?_push]; simp [hsize]
      rw [hkm]
      refine ⟨hadd.2.2.1, by rw [hadd.2.2.2.1, hwk, hw'], fun O leaves R env resets hR => ?_⟩
      rw [hadd.prior]
      refine Prod.ext ?_ (hv' O leaves R env resets hR)
      show n'.width = _
      rw [prior_fst ({ nodes } : Builder), hwk, hw']

/-- `specializeNodes` copies every node (`CopiesSpec`). -/
theorem specializeNodes_spec {ready : Nat → Nat → Bool} {nodes : Array Node}
    (hwf : ({ nodes } : Builder).Wf) {b₀ : Builder} (hwf₀ : b₀.Wf)
    (h₀ : ({ nodes } : Builder).Extends b₀) :
    ∀ k, k ≤ nodes.size →
      Holds ((List.range k).foldlM (specializeStep ready nodes) #[]) b₀
        (CopiesSpec ready nodes b₀ k)
  | 0, _ => Holds.pure.mpr ⟨hwf₀, Builder.Extends.refl _, rfl, fun i hi => absurd hi (Nat.not_lt_zero _)⟩
  | k + 1, hk => by
    rw [foldlM_range_succ, Holds.bind]
    exact Holds.imp (specializeNodes_spec hwf hwf₀ h₀ k (by omega)) fun m b h =>
      specializeStep_spec hwf h₀ (by omega) h

/-! ## The specialized netlist -/

section Specialize

variable {ready : Nat → Nat → Bool} {B : Built}

/-- What the specialization's run gives (`Built.specializeRun`): a
well-formed netlist that extends `B`'s, the constant `0` of no bits in it,
and the copies of all of `B`'s nodes (`CopiesSpec`). -/
theorem Built.specializeRun_spec (hBwf : B.builder.Wf) :
    (B.specializeRun ready).2.Wf ∧ B.builder.Extends (B.specializeRun ready).2 ∧
      (B.specializeRun ready).1.1 < (B.specializeRun ready).2.nodes.size ∧
      (∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
        (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
        Netlist.prior O leaves R env resets (B.specializeRun ready).2.nodes
          (B.specializeRun ready).1.1 = (0, 0)) ∧
      ∃ b₀, CopiesSpec ready B.nodes b₀ B.nodes.size (B.specializeRun ready).1.2
        (B.specializeRun ready).2 ∧ B.builder.Extends b₀ := by
  have hof : (Builder.ofNodes B.nodes).Wf := Builder.ofNodes_wf hBwf
  have key : Holds (do
      let z ← insert (.const 0 0)
      let m ← specializeNodes ready B.nodes
      return (z, m)) (Builder.ofNodes B.nodes) fun r b =>
        b.Wf ∧ B.builder.Extends b ∧ r.1 < b.nodes.size ∧
        (∀ {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
          (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool),
          Netlist.prior O leaves R env resets b.nodes r.1 = (0, 0)) ∧
        ∃ b₀, CopiesSpec ready B.nodes b₀ B.nodes.size r.2 b ∧ B.builder.Extends b₀ := by
    rw [Holds.bind]
    refine Holds.add insert_adder hof (by simp [Node.args]) fun z b₀ hz => ?_
    have h0 : B.builder.Extends b₀ := hz.2.1
    rw [Holds.bind]
    refine Holds.imp (specializeNodes_spec hBwf hz.1 h0 B.nodes.size (Nat.le_refl _)) fun m b hm => ?_
    refine Holds.pure.mpr ⟨hm.1, h0.trans hm.2.1, Nat.lt_of_lt_of_le hz.2.2.1 hm.2.1.1,
      fun O leaves R env resets => ?_, b₀, hm, h0⟩
    rw [Netlist.prior_extends hz.1 hm.2.1 hz.2.2.1, hz.prior]
    simp [Node.width, Node.valueIn, Node.value]
  exact key _ _ rfl

/-- The specialized netlist is well formed. -/
theorem Built.specialize_wf (hBwf : B.builder.Wf) : (B.specialize ready).builder.Wf :=
  ⟨fun _ _ h => by simp at h, (Built.specializeRun_spec (ready := ready) hBwf).1.2⟩

/-- A node of `B` read as itself in the specialized netlist, or the
constant `0` of no bits past `B`'s (`Built.keepIn`), reads as in `B`, on
every oracle. -/
theorem Built.specialize_val_keep (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (i : Nat) :
    (B.specialize ready).val C O R env resets (B.keepIn (B.specializeRun ready) i) =
      B.val C O R env resets i := by
  obtain ⟨hwf, hext, hz, hz0, -⟩ := Built.specializeRun_spec (ready := ready) hBwf
  unfold Built.keepIn
  split
  · rename_i hi
    exact Netlist.values_extends' O C.flat.leaves R env resets hBwf hext hi
  · rename_i hi
    have := hz0 O C.flat.leaves R env resets
    simp only [Built.val]
    unfold Netlist.prior at this
    rw [show (B.specialize ready).nodes = (B.specializeRun ready).2.nodes from rfl,
      (Prod.mk.inj this).2, Array.getElem?_eq_none (by rw [Netlist.values_size]; omega)]
    rfl

/-- A node of `B` read at its copy in the specialized netlist
(`Built.copyIn`) reads as in `B` wherever the readinesses `ready` names
are 1. -/
theorem Built.specialize_val_copy (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (hR : ReadyHolds ready O C.flat.leaves R) (i : Nat) :
    (B.specialize ready).val C O R env resets (B.copyIn (B.specializeRun ready) i) =
      B.val C O R env resets i := by
  obtain ⟨hwf, hext, hz, hz0, b₀, hm, -⟩ := Built.specializeRun_spec (ready := ready) hBwf
  unfold Built.copyIn
  split
  · rename_i hi
    have := (hm.2.2.2 i hi).2.2 O C.flat.leaves R env resets hR
    exact congrArg Prod.snd this
  · rename_i hi
    have := hz0 O C.flat.leaves R env resets
    simp only [Built.val]
    unfold Netlist.prior at this
    rw [show (B.specialize ready).nodes = (B.specializeRun ready).2.nodes from rfl,
      (Prod.mk.inj this).2, Array.getElem?_eq_none (by rw [Netlist.values_size]; omega)]
    rfl

/-- A leaf's step reads its roots' values only. -/
theorem Built.stepLeaf_map {val val' f : Nat → Nat} (hf : ∀ i, val' (f i) = val i) (O : Oracle)
    (c : String) (σ : Binding) (resets ext : String → Bool)
    {J : Interface} (l : Leaf J) (lr : LeafRoot) (st : l.State O) :
    Built.stepLeaf val' O c σ resets ext l (lr.map f) st =
      Built.stepLeaf val O c σ resets ext l lr st := by
  cases l <;> cases lr <;> simp only [Built.stepLeaf, LeafRoot.map, hf]
  · rename_i m mr
    congr 2
    simp only [List.getElem?_map, Option.bind_map]
    congr 1 <;> (congr 1; funext p; simp [hf])
  · rename_i e args er
    congr 2
    funext k
    simp only [List.getElem?_map]
    cases er.actions[k.val]? <;> simp [hf]

theorem Built.specialize_values :
    (B.specialize ready).values = B.values.map (Option.map fun (r, ok) =>
      (B.copyIn (B.specializeRun ready) r, B.copyIn (B.specializeRun ready) ok)) := rfl

theorem Built.specialize_actions :
    (B.specialize ready).actions = B.actions.map (Option.map (B.copyIn (B.specializeRun ready))) :=
  rfl

/-- The roots of a leaf of the specialized netlist are its roots in `B`
on the copies. -/
theorem Built.specialize_leaf (j : Nat) :
    (B.specialize ready).leaves.getD j .childless =
      (B.leaves.getD j .childless).map (B.copyIn (B.specializeRun ready)) := by
  simp only [Built.specialize, List.getD_eq_getElem?_getD, List.getElem?_map]
  cases B.leaves[j]? <;> rfl

/-- The specialized netlist's tick from the state it reads is `B`'s
wherever the readinesses `ready` names are 1. -/
theorem Built.specialize_stepCore (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets ext : String → Bool) (R : D.State O) :
    (B.specialize ready).stepCore C O c env resets ext R = B.stepCore C O c env resets ext R := by
  simp only [Built.stepCore]
  congr 2
  funext j
  rw [Built.specialize_leaf]
  exact Built.stepLeaf_map (Built.specialize_val_copy hBwf C O _ env resets (hR _)) O c _ resets
    ext _ _ _

/-- The schedule of a clock in the specialized netlist: `B`'s, the rules'
`fire`s on the copies. -/
theorem Built.specialize_clockRoots (c : String) :
    (B.specialize ready).clockRoots c = (B.clockRoots c).map fun cr =>
      { cr with fires := cr.fires.map fun (n, i) => (n, B.copyIn (B.specializeRun ready) i) } := by
  simp only [Built.clockRoots, Built.specialize, List.find?_map]
  rfl

/-- What the environment sees of the specialized netlist's tick is what it
sees of `B`'s, wherever the readinesses `ready` names are 1. -/
theorem Built.specialize_outputsCore (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (B.specialize ready).outputsCore C O c env resets R = B.outputsCore C O c env resets R := by
  have hv := fun R' => Built.specialize_val_copy hBwf C O R' env resets (hR R') (ready := ready)
  simp only [Built.outputsCore, Built.specialize_clockRoots, Option.map_map, Function.comp_def]
  congr 1
  · funext m
    split
    · simp only [Built.specialize_values, List.getElem?_map]
      cases B.values[m.val]? with
      | none => rfl
      | some v => cases v <;> simp [hv]
    · rfl
  · funext m
    split
    · simp only [Built.specialize_actions, List.getElem?_map]
      cases B.actions[m.val]? with
      | none => rfl
      | some v => cases v <;> simp [hv]
    · rfl

/-- The rules the specialized netlist fires are `B`'s, wherever the
readinesses `ready` names are 1. -/
theorem Built.specialize_firedCore (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (B.specialize ready).firedCore C O c env resets R = B.firedCore C O c env resets R := by
  have hv := fun R' => Built.specialize_val_copy hBwf C O R' env resets (hR R') (ready := ready)
  simp only [Built.firedCore, Built.specialize_clockRoots, Option.map_map, Function.comp_def,
    List.map_map, hv]

/-- The derived resets' roots of the specialized netlist are `B`'s own
nodes (`Built.keepIn`). -/
theorem Built.specialize_lookup (rs : String) :
    (B.specialize ready).derived.lookup rs =
      (B.derived.lookup rs).map (B.keepIn (B.specializeRun ready)) := by
  simp only [Built.specialize]
  induction B.derived with
  | nil => rfl
  | cons p l ih =>
    obtain ⟨n, i⟩ := p
    simp only [List.map_cons, List.lookup]
    split <;> simp_all

/-- The specialized netlist reads a reset as `B` does, when its names read
`B`'s derived wires where `B`'s read them. -/
theorem Built.specialize_readReset {D : Design} (C : Compiled D) {wire wire' : Nat → Nat}
    (hw : ∀ i, wire' (B.keepIn (B.specializeRun ready) i) = wire i) (ports : String → Bool) :
    (B.specialize ready).readReset C wire' ports = B.readReset C wire ports := by
  funext rs
  unfold Built.readReset
  rw [Built.specialize_lookup]
  cases B.derived.lookup rs with
  | none => rfl
  | some i => simp only [Option.map_some, hw]

/-- The specialized netlist's derived wires are `B`'s (`Built.DerivedWires`),
on every oracle. -/
theorem Built.specialize_derivedWires (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (h : B.DerivedWires C) : (B.specialize ready).DerivedWires C := by
  refine ⟨by simp [Built.specialize, h.1], fun k hk => ?_⟩
  obtain ⟨i, hi, hv⟩ := h.2 k hk
  refine ⟨B.keepIn (B.specializeRun ready) i, ?_, fun hO R env resets => ?_⟩
  · simp [Built.specialize, List.getElem?_map, hi]
  · rw [Built.specialize_val_keep hBwf]
    exact hv hO R env resets

/-! ## The printed module of the specialized netlist -/

/-- The reading of the resets of the specialized netlist's printed module
is `B`'s. -/
theorem Plan.specialize_readAt (hBwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    Plan.readAt (B.specialize ready) C O c env resets R = Plan.readAt B C O c env resets R :=
  Built.specialize_readReset C (Built.specialize_val_keep hBwf C O _ env _) _

/-- The specialized netlist's printed module ticks as `B`'s, wherever the
readinesses `ready` names are 1, for a `B` whose derived roots are the
derived resets' wires. -/
theorem Plan.specialize_step (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (plan (B.specialize ready)).step (B.specialize ready) C O c env resets R =
      (plan B).step B C O c env resets R := by
  have hder' := Built.specialize_derivedWires (ready := ready) hBwf hder
  simp only [Plan.step]
  rw [hder'.start_eq hV, hder.start_eq hV, hder'.settleAll_eq hV, hder.settleAll_eq hV,
    Plan.specialize_readAt hBwf, Plan.stepCore_eq (Built.specialize_wf hBwf), Plan.stepCore_eq hBwf,
    Built.specialize_stepCore hBwf C O hR]

/-- What the environment sees of the specialized netlist's printed module
is what it sees of `B`'s, under `Plan.specialize_step`'s hypotheses. -/
theorem Plan.specialize_outputs (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (plan (B.specialize ready)).outputs (B.specialize ready) C O c env resets R =
      (plan B).outputs B C O c env resets R := by
  have hder' := Built.specialize_derivedWires (ready := ready) hBwf hder
  simp only [Plan.outputs]
  rw [hder'.start_eq hV, hder.start_eq hV, Plan.specialize_readAt hBwf,
    Plan.outputsCore_eq (Built.specialize_wf hBwf), Plan.outputsCore_eq hBwf,
    Built.specialize_outputsCore hBwf C O hR]

/-- The rules the specialized netlist's printed module fires are `B`'s,
under `Plan.specialize_step`'s hypotheses. -/
theorem Plan.specialize_fired (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    (hR : ∀ R, ReadyHolds ready O C.flat.leaves R) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (plan (B.specialize ready)).fired (B.specialize ready) C O c env resets R =
      (plan B).fired B C O c env resets R := by
  have hder' := Built.specialize_derivedWires (ready := ready) hBwf hder
  simp only [Plan.fired]
  rw [hder'.start_eq hV, hder.start_eq hV, Plan.specialize_readAt hBwf,
    Plan.firedCore_eq (Built.specialize_wf hBwf), Plan.firedCore_eq hBwf,
    Built.specialize_firedCore hBwf C O hR]

/-- Under any solution of its equations as its text reads them, a printed
module's tick is the one with every name read as its node's value. -/
theorem Plan.stepWith_eq_step {B : Built} (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    {c : String} (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (plan B).stepWith B C O c env resets R wire = (plan B).step B C O c env resets R := by
  simp only [Plan.stepWith, Plan.step]
  rw [Plan.stepWithCore_eq hBwf C O c env _ _ _ hsol.1,
    hsol.readReset_eq hBwf hder hV env (C.resetsAt O c resets (B.start C O c resets R))]
  rfl

/-- What the environment sees under any solution, as `Plan.stepWith_eq_step`. -/
theorem Plan.outputsWith_eq_outputs {B : Built} (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    {c : String} (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (plan B).outputsWith B C O c env resets R wire = (plan B).outputs B C O c env resets R := by
  simp only [Plan.outputsWith, Plan.outputs]
  rw [Plan.outputsWithCore_eq hBwf C O c env _ _ hsol.1,
    hsol.readReset_eq hBwf hder hV env (C.resetsAt O c resets (B.start C O c resets R))]
  rfl

/-- The rules fired under any solution, as `Plan.stepWith_eq_step`. -/
theorem Plan.firedWith_eq_fired {B : Built} (hBwf : B.builder.Wf) {D : Design} {C : Compiled D}
    (hder : B.DerivedWires C) {O : Oracle} (hV : ∀ j, (C.flat.leaves j).ValueTotal O)
    {c : String} (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (plan B).firedWith B C O c env resets R wire = (plan B).fired B C O c env resets R := by
  simp only [Plan.firedWith, Plan.fired]
  rw [Plan.firedWithCore_eq hBwf C O c env _ _ hsol.1,
    hsol.readReset_eq hBwf hder hV env (C.resetsAt O c resets (B.start C O c resets R))]
  rfl

end Specialize

/-! ## The printed module's theorems -/

/-- The oracle `O` accepts every call of the instances that the printed
module binds to the library's modules whose readiness is `1'b1`
(`readyIn`), on every state and argument: what the printed module assumes
of those modules, and what the library's `bram` does (`Bram.denot`'s
actions always succeed; not proved here of the library's oracle). -/
def ReadyOracle (lib : List Externs.Extern) {D : Design} (C : Compiled D) (O : Oracle) : Prop :=
  ∀ (j : Fin C.flat.S.length) (k : Fin C.flat.S[j].2.actions.length)
    (st : (C.flat.leaves j).State O) (x : C.flat.S[j].2.actions[k].arg.denote),
    readyIn lib C.flat j k = true → (C.flat.leaves j).ready O st k x = true

/-- An extern leaf whose action `k` accepts every argument on `st` has
readiness 1 there. -/
theorem Leaf.extReadyVal_of_ready {O : Oracle} {J : Interface} (l : Leaf J) {e : String}
    {J' : Interface} {args : ExternArgs} (hkind : l.kind = .extern e J' args) (st : l.State O)
    {k : Nat} (hk : k < J.actions.length) (h : ∀ x, l.ready O st ⟨k, hk⟩ x = true) (a : Nat) :
    Leaf.extReadyVal O l st k a = 1 := by
  cases l with
  | extern e' I args' =>
    simp only [Leaf.extReadyVal, hk, ↓reduceDIte, h]
    rfl
  | _ => simp [Leaf.kind] at hkind

/-- An extern leaf's kind names its interface. -/
theorem Leaf.kind_extern_iface {J : Interface} (l : Leaf J) {e : String} {J' : Interface}
    {args : ExternArgs} (hkind : l.kind = .extern e J' args) : J' = J := by
  cases l <;> simp_all [Leaf.kind]

/-- Under a `ReadyOracle`, the readinesses that the printed netlist makes
constants are 1 on every state. -/
theorem readyHolds_of {lib : List Externs.Extern} {D : Design} {C : Compiled D} {O : Oracle}
    (h : ReadyOracle lib C O) (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) :
    ReadyHolds (readyIn lib C.flat) O C.flat.leaves R := by
  intro j k a hr
  unfold readyIn at hr
  split at hr
  · rename_i hj
    refine ⟨hj, ?_⟩
    split at hr
    · rename_i e J' args hkind
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hr
      have hJ := Leaf.kind_extern_iface _ hkind
      subst hJ
      exact Leaf.extReadyVal_of_ready _ hkind _ hr.1
        (fun x => h ⟨j, hj⟩ ⟨k, hr.1⟩ _ x (by simp [readyIn, hj, hkind]; exact hr)) a
    · cases hr
  · cases hr

section Printed

variable {D : Design} {C : Compiled D} (lib : List Externs.Extern)

/-- The printed netlist is well formed. -/
theorem printed_wf : (printed D C lib).builder.Wf :=
  Built.specialize_wf (buildAll_wf D C)

/-- The printed netlist's derived roots are the derived resets' wires. -/
theorem printed_derivedWires : (printed D C lib).DerivedWires C :=
  Built.specialize_derivedWires (buildAll_wf D C) (buildAll_derivedWires D C)

/-- **The printed module is the cycle semantics**: `Design.printed_step_wf`
for the netlist the emitter prints, `buildAll`'s with the readinesses that
are 1 made constants (`printed`), under an oracle whose instances of
those externs accept every call (`ReadyOracle`). -/
theorem _root_.Tuna.Design.printed_ready_step (hwf : D.WF) (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan (printed D C lib)).step (printed D C lib) C O c env resets R =
      (D.tick .fjfj O c env R resets).1 := by
  unfold printed
  rw [Plan.specialize_step (buildAll_wf D C) (buildAll_derivedWires D C) (C.valueTotal hO)
    (readyHolds_of hR)]
  exact Design.printed_step_wf (buildAll_extending D C) (buildAll_wf D C)
    (buildAll_derivedWires D C) hwf hC hO hc env resets R

/-- What the environment sees of the printed module's tick, as
`Design.printed_ready_step`. -/
theorem _root_.Tuna.Design.printed_ready_outputs (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan (printed D C lib)).outputs (printed D C lib) C O c env resets R =
      (D.tick .fjfj O c env R resets).2.out.observe := by
  unfold printed
  rw [Plan.specialize_outputs (buildAll_wf D C) (buildAll_derivedWires D C) (C.valueTotal hO)
    (readyHolds_of hR)]
  exact Design.printed_outputs_wf (buildAll_extending D C) (buildAll_wf D C)
    (buildAll_derivedWires D C) hwf hC hO hc env resets R

/-- The printed module's fire expressions, as `Design.printed_ready_step`. -/
theorem _root_.Tuna.Design.printed_ready_fired (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (((plan (printed D C lib)).fired (printed D C lib) C O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((plan (printed D C lib)).fired (printed D C lib) C O c env resets R).filter
        (!·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  unfold printed
  rw [Plan.specialize_fired (buildAll_wf D C) (buildAll_derivedWires D C) (C.valueTotal hO)
    (readyHolds_of hR)]
  exact Design.printed_fired (buildAll_extending D C) (buildAll_wf D C)
    (buildAll_derivedWires D C) hC hO hc env resets R

/-- The printed module under any solution of its equations, as
`Design.printed_ready_step`. -/
theorem _root_.Tuna.Design.printed_ready_step_any (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan (printed D C lib)).SolutionAt (printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((printed D C lib).start C O c resets R)) wire) :
    (plan (printed D C lib)).stepWith (printed D C lib) C O c env resets R wire =
      (D.tick .fjfj O c env R resets).1 := by
  rw [Plan.stepWith_eq_step (printed_wf lib) (printed_derivedWires lib) (C.valueTotal hO) env
    resets R hsol]
  exact Design.printed_ready_step lib hwf hC hO hR hc env resets R

/-- What the environment sees under any solution, as
`Design.printed_ready_step_any`. -/
theorem _root_.Tuna.Design.printed_ready_outputs_any (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan (printed D C lib)).SolutionAt (printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((printed D C lib).start C O c resets R)) wire) :
    (plan (printed D C lib)).outputsWith (printed D C lib) C O c env resets R wire =
      (D.tick .fjfj O c env R resets).2.out.observe := by
  rw [Plan.outputsWith_eq_outputs (printed_wf lib) (printed_derivedWires lib) (C.valueTotal hO)
    env resets R hsol]
  exact Design.printed_ready_outputs lib hwf hC hO hR hc env resets R

/-- The rules fired under any solution, as `Design.printed_ready_step_any`. -/
theorem _root_.Tuna.Design.printed_ready_fired_any (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (hR : ReadyOracle lib C O) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan (printed D C lib)).SolutionAt (printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((printed D C lib).start C O c resets R)) wire) :
    (((plan (printed D C lib)).firedWith (printed D C lib) C O c env resets R wire).filter
        (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((plan (printed D C lib)).firedWith (printed D C lib) C O c env resets R wire).filter
        (!·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  rw [Plan.firedWith_eq_fired (printed_wf lib) (printed_derivedWires lib) (C.valueTotal hO) env
    resets R hsol]
  exact Design.printed_ready_fired lib hC hO hR hc env resets R

/-- The printed derived wires are their assertions, on every clock
(`Design.printed_derived` for the printed netlist): its derived roots are
`buildAll`'s nodes, so no oracle hypothesis is needed. -/
theorem _root_.Tuna.Design.printed_ready_derived (hwf : D.WF) {O : Oracle} (hO : O.TotalOn D)
    (R : D.State O) (env : TickEnv D.iface) (rs : String → Bool) {wire : Nat → Nat}
    (hsol : (plan (printed D C lib)).Solution (printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire) :
    (plan (printed D C lib)).derived =
        (printed D C lib).derived.map (fun p => (p.1, (printed D C lib).unfold p.2)) ∧
      ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ (printed D C lib).derived →
        (decide (((printed D C lib).unfold i).eval O C.flat.leaves
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
              d.polarity.assertedLevel) =
          d.asserted O (fun j => (C.flat.leaves j).toModule)
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) ∧
        ∀ (c : String) (resets : String → Bool), d.clock = c →
          C.resetsAt O c resets R d.name =
            (decide (((printed D C lib).unfold i).eval O C.flat.leaves
              (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
                d.polarity.assertedLevel) := by
  refine ⟨rfl, fun d hd i hmem => ?_⟩
  rw [Plan.eval_unfold_solution (printed_wf lib) hsol i]
  have hmem' : (d.name, i) ∈ (buildAll D C).derived.map fun (n, i) =>
      (n, (buildAll D C).keepIn ((buildAll D C).specializeRun (readyIn lib C.flat)) i) := hmem
  obtain ⟨⟨n, i₀⟩, h₀, he⟩ := List.mem_map.mp hmem'
  simp only [Prod.mk.injEq] at he
  obtain ⟨rfl, rfl⟩ := he
  rw [show (printed D C lib) = (buildAll D C).specialize (readyIn lib C.flat) from rfl,
    Built.specialize_val_keep (buildAll_wf D C)]
  exact (Design.netlist_derived hwf hO R env rs).2 d hd i₀ h₀

end Printed

end Tuna.Verilog
